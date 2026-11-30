using System.Collections.Concurrent;
using WsUtaSystem.Application.DTOs.AttendanceReprocess;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Application.Services;

/// <summary>
/// Reproceso de asistencia por cambios tardíos (ver <see cref="IAttendanceReprocessService"/>).
/// Reglas de integridad:
/// <list type="bullet">
/// <item>Solo se reprocesan días ya vencidos (hasta ayer): los de hoy y los futuros los calcula el cruce de las 07:00.</item>
/// <item>Más antiguo que ATT_REPROCESS_MAX_DAYS no se recalcula solo (descuentos y subsidios mensuales ya pudieron liquidarse): queda en revisión manual.</item>
/// <item>Si el rango tiene días con recuperación ya aplicada, NO se reprocesa mientras ATT_REPROCESS_ALLOW_RECOVERY esté en OFF: el cálculo de
/// planificación descontaba el saldo RecoveryPendingMin sin comprobar si ya lo hizo (script 75 lo corrige para descontar solo la diferencia).
/// Queda en revisión manual hasta activar ese parámetro tras verificarlo con datos reales.</item>
/// <item>Un empleado sin ninguna fila de asistencia está fuera del universo de asistencia: se marca "no aplica".</item>
/// <item>Si el registro cambia mientras se reprocesa, no se marca y sigue pendiente (la huella ya no coincide).</item>
/// </list>
/// </summary>
public sealed class AttendanceReprocessService : IAttendanceReprocessService
{
    public const string ModeParameter = "ATT_REPROCESS_MODE";
    public const string MaxDaysParameter = "ATT_REPROCESS_MAX_DAYS";
    public const string BatchParameter = "ATT_REPROCESS_BATCH";
    public const string AllowRecoveryParameter = "ATT_REPROCESS_ALLOW_RECOVERY";

    private const int DefaultMaxDays = 60;
    private const int DefaultBatch = 50;
    private const int MaxFailuresBeforeReview = 5;

    // Reintentos fallidos por registro (en memoria): un registro que falla siempre no debe reintentarse para siempre.
    private static readonly ConcurrentDictionary<string, int> FailureCounts = new();

    private readonly IAttendanceReprocessRepository _repository;
    private readonly IAttendanceCalculationService _attendance;
    private readonly IParametersRepository _parameters;
    private readonly IAppClock _clock;
    private readonly ILogger<AttendanceReprocessService> _logger;

    public AttendanceReprocessService(
        IAttendanceReprocessRepository repository,
        IAttendanceCalculationService attendance,
        IParametersRepository parameters,
        IAppClock clock,
        ILogger<AttendanceReprocessService> logger)
    {
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _attendance = attendance ?? throw new ArgumentNullException(nameof(attendance));
        _parameters = parameters ?? throw new ArgumentNullException(nameof(parameters));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    private sealed record Settings(bool Enabled, int MaxDays, int Batch, bool AllowRecovery);

    public async Task<AttendanceReprocessResultDto> RunPendingAsync(CancellationToken ct = default)
    {
        var settings = await LoadSettingsAsync(ct);
        var result = new AttendanceReprocessResultDto
        {
            Mode = settings.Enabled ? "ON" : "OFF",
            Pending = await _repository.CountPendingAsync(ct)
        };

        if (!settings.Enabled)
        {
            if (result.Pending > 0)
                _logger.LogInformation("Reproceso de asistencia en modo OFF: {Pending} permisos/vacaciones pendientes (no se reprocesa).", result.Pending);
            return result;
        }

        var plans = await _repository.GetPendingPlansAsync(settings.Batch, ct);
        result.PendingPlans = plans.Count;

        if (result.Pending == 0 && plans.Count == 0)
            return result;

        var items = await _repository.GetPendingAsync(settings.Batch, ct);
        foreach (var item in items)
        {
            ct.ThrowIfCancellationRequested();
            await ProcessItemAsync(item, settings, result, ct);
        }
        foreach (var plan in plans)
        {
            ct.ThrowIfCancellationRequested();
            await ProcessPlanAsync(plan, settings, result, ct);
        }

        _logger.LogInformation("Reproceso de asistencia: {Result}", result);
        return result;
    }

    public async Task<(string Mode, int PendingCount, IReadOnlyList<PendingAttendanceLeaveDto> Items)> GetPendingPreviewAsync(int limit, CancellationToken ct = default)
    {
        var settings = await LoadSettingsAsync(ct);
        var count = await _repository.CountPendingAsync(ct);
        var items = count == 0 ? Array.Empty<PendingAttendanceLeaveDto>() : await _repository.GetPendingAsync(limit, ct);
        return (settings.Enabled ? "ON" : "OFF", count, items);
    }

    public async Task<bool> ReprocessRangeAsync(int employeeId, DateTime from, DateTime to, string reason, CancellationToken ct = default)
    {
        var settings = await LoadSettingsAsync(ct);
        if (!settings.Enabled)
        {
            _logger.LogInformation(
                "Reproceso inmediato omitido (modo OFF). EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd} Motivo={Reason}. Lo atrapará la reconciliación.",
                employeeId, from, to, reason);
            return false;
        }

        var (yesterday, cap) = Window(settings);
        var effectiveFrom = from.Date < cap ? cap : from.Date;
        var effectiveTo = to.Date > yesterday ? yesterday : to.Date;
        if (effectiveTo < effectiveFrom)
            return false;

        var info = await _repository.GetRangeInfoAsync(employeeId, effectiveFrom, effectiveTo, ct);
        if (!info.EmployeeHasAnyCalculation)
            return false;
        if (info.RecoveryDays > 0 && !settings.AllowRecovery)
        {
            _logger.LogWarning(
                "Reproceso inmediato NO realizado: el rango tiene {Days} día(s) con recuperación aplicada. EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd} Motivo={Reason}",
                info.RecoveryDays, employeeId, effectiveFrom, effectiveTo, reason);
            return false;
        }

        await _attendance.ProcessAttendanceRunRangeAsync(effectiveFrom, effectiveTo, employeeId, ct);
        _logger.LogInformation(
            "Reproceso inmediato de asistencia realizado. EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd} Motivo={Reason}",
            employeeId, effectiveFrom, effectiveTo, reason);
        return true;
    }

    private async Task ProcessItemAsync(PendingAttendanceLeaveDto item, Settings settings, AttendanceReprocessResultDto result, CancellationToken ct)
    {
        var key = $"{item.SourceType}{item.SourceId}";
        var (_, cap) = Window(settings);
        var from = item.PastFromDate.Date;
        var to = item.PastToDate.Date;

        try
        {
            // Totalmente anterior al tope: no se recalcula solo.
            if (to < cap)
            {
                await MarkAsync(item, "REVIEW", ct);
                result.Review++;
                _logger.LogWarning("Asistencia: {Key} es anterior al tope de {Max} días; queda en revisión manual. EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd}",
                    key, settings.MaxDays, item.EmployeeId, from, to);
                return;
            }

            var effectiveFrom = from < cap ? cap : from;
            var info = await _repository.GetRangeInfoAsync(item.EmployeeId, effectiveFrom, to, ct);

            if (!info.EmployeeHasAnyCalculation)
            {
                await MarkAsync(item, "NA", ct);
                result.NotApplicable++;
                return;
            }

            if (info.RecoveryDays > 0 && !settings.AllowRecovery)
            {
                await MarkAsync(item, "REVIEW", ct);
                result.Review++;
                _logger.LogWarning("Asistencia: {Key} tiene {Days} día(s) con recuperación aplicada; no se reprocesa (revisión manual). EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd}",
                    key, info.RecoveryDays, item.EmployeeId, effectiveFrom, to);
                return;
            }

            await _attendance.ProcessAttendanceRunRangeAsync(effectiveFrom, to, item.EmployeeId, ct);

            // Si se recortó por el tope, la parte antigua sigue sin corregir: queda visible en revisión.
            var state = effectiveFrom > from ? "REVIEW" : "OK";
            await MarkAsync(item, state, ct);
            if (state == "OK") result.Reprocessed++; else result.Review++;
            FailureCounts.TryRemove(key, out _);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            result.Failed++;
            var attempts = FailureCounts.AddOrUpdate(key, 1, (_, n) => n + 1);
            _logger.LogError(ex, "Asistencia: falló el reproceso de {Key} (intento {Attempts}). EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd}",
                key, attempts, item.EmployeeId, from, to);

            if (attempts >= MaxFailuresBeforeReview)
            {
                try { await MarkAsync(item, "REVIEW", ct); FailureCounts.TryRemove(key, out _); }
                catch (Exception markEx) { _logger.LogError(markEx, "Asistencia: no se pudo marcar {Key} en revisión tras {Attempts} fallos.", key, attempts); }
            }
        }
    }

    /// <summary>
    /// Plan masivo de vacaciones (M): afecta a todo un departamento o a toda la institución, así que se reprocesa el rango completo.
    /// Planificación de tiempo (T): solo los empleados del plan. Mismas reglas de tope y de recuperación que permisos/vacaciones.
    /// </summary>
    private async Task ProcessPlanAsync(PendingAttendancePlanDto plan, Settings settings, AttendanceReprocessResultDto result, CancellationToken ct)
    {
        var key = $"{plan.SourceType}{plan.SourceId}";
        var (_, cap) = Window(settings);
        var from = plan.PastFromDate.Date;
        var to = plan.PastToDate.Date;

        try
        {
            if (to < cap)
            {
                await MarkPlanAsync(plan, "REVIEW", ct);
                result.Review++;
                _logger.LogWarning("Asistencia: plan {Key} es anterior al tope de {Max} días; queda en revisión manual.", key, settings.MaxDays);
                return;
            }

            var effectiveFrom = from < cap ? cap : from;
            if (!settings.AllowRecovery && await _repository.CountRecoveryDaysAnyEmployeeAsync(effectiveFrom, to, ct) > 0)
            {
                await MarkPlanAsync(plan, "REVIEW", ct);
                result.Review++;
                _logger.LogWarning("Asistencia: plan {Key} cae en días con recuperación aplicada; no se reprocesa (revisión manual).", key);
                return;
            }

            if (plan.SourceType == "M")
            {
                await _attendance.ProcessAttendanceRunRangeAsync(effectiveFrom, to, null, ct);
            }
            else
            {
                foreach (var employeeId in await _repository.GetTimePlanEmployeeIdsAsync(plan.SourceId, ct))
                {
                    ct.ThrowIfCancellationRequested();
                    var info = await _repository.GetRangeInfoAsync(employeeId, effectiveFrom, to, ct);
                    if (info.EmployeeHasAnyCalculation)
                        await _attendance.ProcessAttendanceRunRangeAsync(effectiveFrom, to, employeeId, ct);
                }
            }

            var state = effectiveFrom > from ? "REVIEW" : "OK";
            await MarkPlanAsync(plan, state, ct);
            if (state == "OK") result.PlansReprocessed++; else result.Review++;
            FailureCounts.TryRemove(key, out _);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            result.Failed++;
            var attempts = FailureCounts.AddOrUpdate(key, 1, (_, n) => n + 1);
            _logger.LogError(ex, "Asistencia: falló el reproceso del plan {Key} (intento {Attempts}).", key, attempts);
            if (attempts >= MaxFailuresBeforeReview)
            {
                try { await MarkPlanAsync(plan, "REVIEW", ct); FailureCounts.TryRemove(key, out _); }
                catch (Exception markEx) { _logger.LogError(markEx, "Asistencia: no se pudo marcar el plan {Key} en revisión.", key); }
            }
        }
    }

    private async Task MarkPlanAsync(PendingAttendancePlanDto plan, string state, CancellationToken ct)
    {
        var rows = await _repository.MarkPlanAsync(plan.SourceType, plan.SourceId, state, plan.Fingerprint, ct);
        if (rows == 0)
            _logger.LogInformation("Asistencia: plan {Type}{Id} cambió mientras se procesaba; sigue pendiente.", plan.SourceType, plan.SourceId);
    }

    private async Task MarkAsync(PendingAttendanceLeaveDto item, string state, CancellationToken ct)
    {
        var rows = await _repository.MarkAsync(item.SourceType, item.SourceId, state, item.Fingerprint, ct);
        if (rows == 0)
            _logger.LogInformation("Asistencia: {Type}{Id} cambió mientras se procesaba; sigue pendiente para la próxima corrida.", item.SourceType, item.SourceId);
    }

    /// <summary>Ayer y la fecha más antigua que se reprocesa sola (hoy - ATT_REPROCESS_MAX_DAYS).</summary>
    private (DateTime Yesterday, DateTime Cap) Window(Settings settings)
    {
        var today = _clock.Today.ToDateTime(TimeOnly.MinValue);
        return (today.AddDays(-1), today.AddDays(-settings.MaxDays));
    }

    private async Task<Settings> LoadSettingsAsync(CancellationToken ct)
    {
        var mode = await ReadAsync(ModeParameter, ct);
        var maxDays = int.TryParse(await ReadAsync(MaxDaysParameter, ct), out var d) && d > 0 ? d : DefaultMaxDays;
        var batch = int.TryParse(await ReadAsync(BatchParameter, ct), out var b) && b > 0 ? Math.Min(b, 500) : DefaultBatch;
        // ATT_REPROCESS_ALLOW_RECOVERY (OFF por defecto o si el parámetro no existe): solo se activa tras verificar con datos reales
        // que la recuperación descuenta el saldo por diferencia (script 75).
        var allowRecovery = string.Equals((await ReadAsync(AllowRecoveryParameter, ct))?.Trim(), "ON", StringComparison.OrdinalIgnoreCase);
        return new Settings(string.Equals(mode?.Trim(), "ON", StringComparison.OrdinalIgnoreCase), maxDays, batch, allowRecovery);
    }

    private async Task<string?> ReadAsync(string name, CancellationToken ct)
    {
        var list = await _parameters.GetByNameAsync(name, ct);
        return list.FirstOrDefault(p => p.IsActive)?.Pvalues;
    }
}
