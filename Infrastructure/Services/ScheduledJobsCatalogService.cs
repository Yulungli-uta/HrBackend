using System.Net.Mail;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Common.Interfaces;
using WsUtaSystem.Application.DTOs.ScheduledJobs;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Application.Interfaces.Services;
using WsUtaSystem.Infrastructure.Repositories;

namespace WsUtaSystem.Infrastructure.Services;

/// <summary>
/// Configuración de tareas programadas (HR.tbl_ScheduledJobs) cruzada con el programador (Quartz) y el log de ejecuciones.
/// Las claves son las de las clases de trabajo registradas en el código: la tabla decide cuándo corren y si están activas, nunca qué código ejecutan.
/// Inactivar PAUSA el trigger (no lo elimina: Quartz borraría un trabajo no durable al quedarse sin triggers).
/// </summary>
public sealed class ScheduledJobsCatalogService : IScheduledJobsCatalogService
{
    private const int MaxEmails = 10;

    // Texto legible de los horarios sembrados; cualquier otro cron se muestra tal cual.
    private static readonly Dictionary<string, string> FriendlySchedules = new(StringComparer.Ordinal)
    {
        ["0 0 7 * * ?"] = "Todos los días 07:00",
        ["0 0/5 * * * ?"] = "Cada 5 minutos",
        ["0 0 3 1 * ?"] = "Día 1 de cada mes 03:00",
        ["0 30 0 1 * ?"] = "Día 1 de cada mes 00:30",
        ["0 0 1 * * ?"] = "Todos los días 01:00",
        ["0 15,45 6-19 * * ?"] = "Cada 30 min (:15 y :45) de 06:00 a 19:59",
        ["0 0 2 * * ?"] = "Todos los días 02:00",
    };

    // El programador siempre existe (toda tarea se puede ejecutar a mano). Con Quartz:EnableJobs = false no se crean ni se alteran horarios: nada corre solo.
    private readonly ISchedulerFactory? _schedulerFactory;
    private readonly IScheduledJobsRepository _repository;
    private readonly IScheduledJobDefinitionProvider _definitions;
    private readonly IParametersRepository _parameters;
    private readonly IAppClock _clock;
    private readonly ICurrentUserService _currentUser;
    private readonly ILogger<ScheduledJobsCatalogService> _logger;
    private readonly bool _automaticSchedules;

    public ScheduledJobsCatalogService(
        IScheduledJobsRepository repository,
        IScheduledJobDefinitionProvider definitions,
        IParametersRepository parameters,
        IAppClock clock,
        ICurrentUserService currentUser,
        ILogger<ScheduledJobsCatalogService> logger,
        IConfiguration configuration,
        ISchedulerFactory? schedulerFactory = null)
    {
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _definitions = definitions ?? throw new ArgumentNullException(nameof(definitions));
        _parameters = parameters ?? throw new ArgumentNullException(nameof(parameters));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _currentUser = currentUser ?? throw new ArgumentNullException(nameof(currentUser));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
        _schedulerFactory = schedulerFactory;
        _automaticSchedules = (configuration ?? throw new ArgumentNullException(nameof(configuration))).GetValue<bool>("Quartz:EnableJobs");
    }

    public async Task<IReadOnlyList<ScheduledJobInfoDto>> GetJobsAsync(CancellationToken ct = default)
    {
        var scheduler = _schedulerFactory is null ? null : await _schedulerFactory.GetScheduler(ct);
        var result = new List<ScheduledJobInfoDto>();
        foreach (var rec in await _repository.GetAllAsync(ct))
            result.Add(await ToDtoAsync(rec, scheduler, ct));
        return result;
    }

    public async Task<IReadOnlyList<ScheduledJobDefinitionDto>> GetAvailableAsync(CancellationToken ct = default)
    {
        var existing = (await _repository.GetAllAsync(ct)).Select(r => r.JobKey).ToHashSet(StringComparer.Ordinal);
        return _definitions.GetDefinitions().Where(d => !existing.Contains(d.Key)).OrderBy(d => d.Category).ThenBy(d => d.Name).ToList();
    }

    public async Task<ScheduledJobInfoDto> CreateAsync(ScheduledJobCreateDto create, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(create);
        // Solo se pueden dar de alta claves que existen en el código: nunca una clave arbitraria.
        var def = _definitions.GetDefinitions().FirstOrDefault(d => string.Equals(d.Key, create.Key, StringComparison.Ordinal))
            ?? throw new ArgumentException("Esa tarea no existe en el código.");

        var cron = string.IsNullOrWhiteSpace(create.CronExpression) ? null : create.CronExpression.Trim();
        if (cron is not null)
        {
            var preview = PreviewCron(cron, 5);
            if (!preview.Valid) throw new ArgumentException(preview.Error ?? "El horario (cron) no es válido.");
            if (preview.NextRuns.Count >= 2 && Enumerable.Range(1, preview.NextRuns.Count - 1).Min(i => (preview.NextRuns[i] - preview.NextRuns[i - 1]).TotalSeconds) < def.MinIntervalSeconds)
                throw new ArgumentException($"El horario es más frecuente que el mínimo permitido para esta tarea ({def.MinIntervalSeconds} s).");
        }
        create.CronExpression = cron;
        var saved = await _repository.CreateAsync(def, create, _currentUser.EmployeeId, ct);
        var scheduler = _schedulerFactory is null ? null : await _schedulerFactory.GetScheduler(ct);
        await ApplyAsync(saved, scheduler, ct);
        _logger.LogInformation("Tarea programada {Job} dada de alta. Usuario={User}", saved.JobKey, _currentUser.EmployeeId);
        return await ToDtoAsync(saved, scheduler, ct);
    }

    public async Task<ScheduledJobInfoDto> UpdateAsync(string jobKey, ScheduledJobUpdateDto update, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(update);
        var current = await _repository.GetByKeyAsync(jobKey, ct) ?? throw new KeyNotFoundException("Tarea no encontrada.");

        var cron = string.IsNullOrWhiteSpace(update.CronExpression) ? null : update.CronExpression.Trim();
        if (cron is not null)
        {
            var preview = PreviewCron(cron, 5);
            if (!preview.Valid) throw new ArgumentException(preview.Error ?? "El horario (cron) no es válido.");
            if (preview.NextRuns.Count >= 2)
            {
                var minGap = Enumerable.Range(1, preview.NextRuns.Count - 1).Min(i => (preview.NextRuns[i] - preview.NextRuns[i - 1]).TotalSeconds);
                if (minGap < current.MinIntervalSeconds)
                    throw new ArgumentException($"El horario es más frecuente que el mínimo permitido para esta tarea ({current.MinIntervalSeconds} s).");
            }
        }

        if (update.NotifyAfterFailures is < 1 or > 100)
            throw new ArgumentException("Los fallos seguidos para avisar deben estar entre 1 y 100.");

        var emails = NormalizeEmails(update.NotificationEmails);
        if (update.NotifyOnFailure && emails is null)
            throw new ArgumentException("Para activar el aviso por correo indique al menos un correo.");

        var disabling = current.IsEnabled && !update.IsEnabled;
        var scheduleChange = !string.Equals(current.CronExpression, cron, StringComparison.Ordinal);
        if (disabling && string.IsNullOrWhiteSpace(update.Reason))
            throw new ArgumentException("Indique el motivo para inactivar la tarea.");
        if (current.IsCritical && (disabling || scheduleChange))
        {
            if (!update.ConfirmCritical) throw new ArgumentException("Es una tarea crítica: confirme el cambio de forma explícita.");
            if (string.IsNullOrWhiteSpace(update.Reason)) throw new ArgumentException("Indique el motivo del cambio en una tarea crítica.");
        }

        var newMode = string.IsNullOrWhiteSpace(update.Mode) ? null : update.Mode.Trim().ToUpperInvariant();
        if (newMode is not null && newMode is not ("ON" or "OFF"))
            throw new ArgumentException("El modo debe ser ON u OFF.");
        if (newMode is not null && string.IsNullOrWhiteSpace(current.ModeParameter))
            throw new ArgumentException("Esta tarea no tiene modo configurable.");

        update.CronExpression = cron;
        update.NotificationEmails = emails;
        var saved = await _repository.UpdateAsync(jobKey, update, _currentUser.EmployeeId, update.ConcurrencyStamp, ct);

        if (newMode is not null)
        {
            // El modo vive en HR.tbl_Parameters (única fuente); la auditoría registra quién y cuándo lo cambió.
            var parameter = (await _parameters.GetByNameAsync(current.ModeParameter!, ct)).FirstOrDefault(p => p.IsActive)
                ?? throw new InvalidOperationException($"No existe el parámetro de modo {current.ModeParameter}.");
            if (!string.Equals(parameter.Pvalues?.Trim(), newMode, StringComparison.OrdinalIgnoreCase))
            {
                parameter.Pvalues = newMode;
                await _parameters.UpdateAsync(parameter.ParameterId, parameter, ct);
                _logger.LogInformation("Modo de la tarea {Job} cambiado a {Mode}. Usuario={User}", jobKey, newMode, _currentUser.EmployeeId);
            }
        }

        var scheduler = _schedulerFactory is null ? null : await _schedulerFactory.GetScheduler(ct);
        await ApplyAsync(saved, scheduler, ct);
        _logger.LogInformation("Tarea programada {Job} modificada. Usuario={User} Activa={Enabled}", jobKey, _currentUser.EmployeeId, saved.IsEnabled);
        return await ToDtoAsync(saved, scheduler, ct);
    }

    public async Task<ScheduledJobRunResultDto> RunAsync(string jobKey, CancellationToken ct = default)
    {
        var rec = await _repository.GetByKeyAsync(jobKey, ct) ?? throw new InvalidOperationException("Trabajo desconocido.");
        if (!string.IsNullOrWhiteSpace(rec.ManualBlockedReason))
            throw new InvalidOperationException(rec.ManualBlockedReason);

        var scheduler = _schedulerFactory is null ? null : await _schedulerFactory.GetScheduler(ct);
        var key = new JobKey(rec.JobKey);
        if (scheduler is null || !await scheduler.CheckExists(key, ct))
            throw new InvalidOperationException("El programador no tiene registrado este trabajo en el entorno actual (Quartz:EnableJobs).");

        var data = new JobDataMap { { "Source", "Manual" } };
        if (_currentUser.EmployeeId is int by) data.Put("TriggeredBy", by);
        await scheduler.TriggerJob(key, data, ct);
        return new ScheduledJobRunResultDto { Key = rec.JobKey, Accepted = true, Message = $"'{rec.Name}' se inició en segundo plano. El resultado queda en el registro de ejecuciones." };
    }

    public Task<PagedResultDto<ScheduledJobExecutionDto>> GetExecutionsAsync(string jobKey, string? status, DateTime? from, DateTime? to, int page, int pageSize, CancellationToken ct = default) =>
        _repository.GetExecutionsAsync(jobKey, status, from, to, page, pageSize, ct);

    public Task<PagedResultDto<ScheduledJobHistoryDto>> GetHistoryAsync(string jobKey, int page, int pageSize, CancellationToken ct = default) =>
        _repository.GetHistoryAsync(jobKey, page, pageSize, ct);

    public CronPreviewDto PreviewCron(string expression, int count = 5)
    {
        if (string.IsNullOrWhiteSpace(expression) || !CronExpression.IsValidExpression(expression.Trim()))
            return new CronPreviewDto { Valid = false, Error = "La expresión cron no es válida (formato Quartz: segundos minutos horas día mes día-semana)." };

        var cron = new CronExpression(expression.Trim()) { TimeZone = _clock.Zone };
        var runs = new List<DateTime>();
        var from = _clock.NowOffset;
        for (var i = 0; i < Math.Clamp(count, 1, 10); i++)
        {
            var next = cron.GetTimeAfter(from);
            if (next is null) break;
            runs.Add(TimeZoneInfo.ConvertTime(next.Value, _clock.Zone).DateTime);
            from = next.Value;
        }
        return new CronPreviewDto { Valid = true, NextRuns = runs };
    }

    public async Task ApplyAllAsync(CancellationToken ct = default)
    {
        if (_schedulerFactory is null) return;
        var scheduler = await _schedulerFactory.GetScheduler(ct);
        foreach (var rec in await _repository.GetAllAsync(ct))
        {
            try { await ApplyAsync(rec, scheduler, ct); }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                _logger.LogError(ex, "No se pudo aplicar el horario de la tarea {Job}.", rec.JobKey);
            }
        }
    }

    /// <summary>Alinea los triggers del trabajo con la fila: pausa si está inactiva o es solo manual; reprograma si cambió el cron.</summary>
    private async Task ApplyAsync(ScheduledJobRecord rec, IScheduler? scheduler, CancellationToken ct)
    {
        if (scheduler is null || !_automaticSchedules) return;
        var key = new JobKey(rec.JobKey);
        if (!await scheduler.CheckExists(key, ct)) return;

        var triggers = await scheduler.GetTriggersOfJob(key, ct);
        var wanted = rec.IsEnabled && !string.IsNullOrWhiteSpace(rec.CronExpression) && CronExpression.IsValidExpression(rec.CronExpression);

        if (!wanted)
        {
            foreach (var t in triggers)
                if (await scheduler.GetTriggerState(t.Key, ct) != TriggerState.Paused)
                {
                    await scheduler.PauseTrigger(t.Key, ct);
                    _logger.LogInformation("Tarea {Job} pausada (inactiva o solo manual).", rec.JobKey);
                }
            return;
        }

        var tz = ResolveZone(rec.TimeZoneId);
        var builder = (TriggerKey tk) => TriggerBuilder.Create()
            .WithIdentity(tk)
            .ForJob(key)
            .WithCronSchedule(rec.CronExpression!, x => x.InTimeZone(tz))
            .UsingJobData("TimeZone", tz.Id)
            .WithDescription(rec.Name)
            .Build();

        if (triggers.Count == 0)
        {
            await scheduler.ScheduleJob(builder(new TriggerKey(rec.JobKey + "Trigger")), ct);
            _logger.LogInformation("Tarea {Job} programada con cron {Cron}.", rec.JobKey, rec.CronExpression);
            return;
        }

        var first = triggers.First();
        if (first is ICronTrigger cron && cron.CronExpressionString == rec.CronExpression && cron.TimeZone.Id == tz.Id)
        {
            if (await scheduler.GetTriggerState(first.Key, ct) == TriggerState.Paused)
            {
                await scheduler.ResumeTrigger(first.Key, ct);
                _logger.LogInformation("Tarea {Job} reanudada.", rec.JobKey);
            }
            return;
        }

        await scheduler.RescheduleJob(first.Key, builder(first.Key), ct);
        _logger.LogInformation("Tarea {Job} reprogramada con cron {Cron}.", rec.JobKey, rec.CronExpression);
    }

    private async Task<ScheduledJobInfoDto> ToDtoAsync(ScheduledJobRecord rec, IScheduler? scheduler, CancellationToken ct)
    {
        var key = new JobKey(rec.JobKey);
        var registered = scheduler is not null && await scheduler.CheckExists(key, ct);

        DateTime? next = null;
        if (registered && scheduler is not null && rec.IsEnabled)
        {
            var times = new List<DateTimeOffset>();
            foreach (var t in await scheduler.GetTriggersOfJob(key, ct))
                if (await scheduler.GetTriggerState(t.Key, ct) != TriggerState.Paused && t.GetNextFireTimeUtc() is { } n) times.Add(n);
            if (times.Count > 0) next = TimeZoneInfo.ConvertTime(times.Min(), _clock.Zone).DateTime;
        }

        string? mode = null;
        if (!string.IsNullOrWhiteSpace(rec.ModeParameter))
            mode = (await _parameters.GetByNameAsync(rec.ModeParameter, ct)).FirstOrDefault(p => p.IsActive)?.Pvalues?.Trim().ToUpperInvariant() ?? "OFF";

        var blocked = !string.IsNullOrWhiteSpace(rec.ManualBlockedReason);
        return new ScheduledJobInfoDto
        {
            Key = rec.JobKey,
            Name = rec.Name,
            Description = rec.Description ?? "",
            Category = rec.Category,
            CronExpression = rec.CronExpression,
            Schedule = rec.CronExpression is null ? "Solo manual" : FriendlySchedules.GetValueOrDefault(rec.CronExpression, $"Cron: {rec.CronExpression}"),
            TimeZoneId = rec.TimeZoneId,
            MinIntervalSeconds = rec.MinIntervalSeconds,
            IsEnabled = rec.IsEnabled,
            IsCritical = rec.IsCritical,
            Registered = registered,
            CanRunManually = registered && !blocked,
            ManualNote = blocked ? rec.ManualBlockedReason : registered ? null : "El programador no tiene registrado este trabajo en el entorno actual (Quartz:EnableJobs).",
            Mode = mode,
            NextRunAt = next,
            LastRunAt = rec.LastRunAt,
            LastRunStatus = rec.LastRunStatus,
            LastDurationMs = rec.LastRunDurationMs,
            LastError = rec.LastRunError,
            LastRunSource = rec.LastRunSource,
            LastSuccessAt = rec.LastSuccessAt,
            ConsecutiveFailures = rec.ConsecutiveFailures,
            ActivatedAt = rec.ActivatedAt,
            ActivatedBy = rec.ActivatedBy,
            DeactivatedAt = rec.DeactivatedAt,
            DeactivatedBy = rec.DeactivatedBy,
            DeactivationReason = rec.DeactivationReason,
            Observations = rec.Observations,
            NotifyOnFailure = rec.NotifyOnFailure,
            NotifyAfterFailures = rec.NotifyAfterFailures,
            NotificationEmails = rec.NotificationEmails,
            LastNotifiedAt = rec.LastNotifiedAt,
            ConcurrencyStamp = ScheduledJobsRepository.Stamp(rec)
        };
    }

    private TimeZoneInfo ResolveZone(string id)
    {
        try { return TimeZoneInfo.FindSystemTimeZoneById(id); }
        catch (TimeZoneNotFoundException) { return _clock.Zone; }
    }

    private static string? NormalizeEmails(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var parts = raw.Split(new[] { ';', ',' }, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length > MaxEmails) throw new ArgumentException($"Máximo {MaxEmails} correos.");
        var list = new List<string>();
        foreach (var p in parts)
        {
            if (!MailAddress.TryCreate(p, out var addr) || !string.Equals(addr.Address, p, StringComparison.OrdinalIgnoreCase) || !addr.Host.Contains('.'))
                throw new ArgumentException($"El correo '{p}' no es válido.");
            if (!list.Contains(p, StringComparer.OrdinalIgnoreCase)) list.Add(p);
        }
        var joined = string.Join(';', list);
        if (joined.Length > 500) throw new ArgumentException("La lista de correos es demasiado larga.");
        return joined;
    }
}
