using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.DTOs.Email;
using WsUtaSystem.Application.Interfaces.Email;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Escucha cada ejecución de un trabajo (sin tocar las clases de trabajo): actualiza el resumen de la última ejecución en
/// HR.tbl_ScheduledJobs y envía el aviso por correo cuando la tarea falla (o se recupera) según su configuración.
/// El detalle completo de cada corrida lo escribe <see cref="BaseJob"/> en HR.tbl_JobExecutionLog.
/// </summary>
public sealed class ScheduledJobRunListener : IJobListener
{
    private static readonly TimeSpan RenotifyAfter = TimeSpan.FromHours(24);

    private readonly IScheduledJobsRepository _repository;
    private readonly IEmailDispatcher _email;
    private readonly IAppClock _clock;
    private readonly ILogger<ScheduledJobRunListener> _logger;

    public ScheduledJobRunListener(IScheduledJobsRepository repository, IEmailDispatcher email, IAppClock clock, ILogger<ScheduledJobRunListener> logger)
    {
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _email = email ?? throw new ArgumentNullException(nameof(email));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    public string Name => "ScheduledJobRunListener";

    public Task JobToBeExecuted(IJobExecutionContext context, CancellationToken cancellationToken = default) => Task.CompletedTask;

    public Task JobExecutionVetoed(IJobExecutionContext context, CancellationToken cancellationToken = default) => Task.CompletedTask;

    public async Task JobWasExecuted(IJobExecutionContext context, JobExecutionException? jobException, CancellationToken cancellationToken = default)
    {
        try
        {
            var jobKey = context.JobDetail.Key.Name;
            var map = context.MergedJobDataMap;
            var source = map.ContainsKey("Source") ? map.GetString("Source") ?? "Quartz" : "Quartz";
            int? triggeredBy = map.ContainsKey("TriggeredBy") ? map.GetInt("TriggeredBy") : null;
            var failed = jobException is not null;
            var noWork = !failed && context.Get("NoWorkDone") is true && source == "Quartz";

            if (noWork)
            {
                // Pasada sin nada que hacer (p. ej. reproceso sin pendientes): no es una "ejecución" que mostrar.
                await _repository.TouchEvaluatedAsync(jobKey, CancellationToken.None);
                return;
            }

            var started = TimeZoneInfo.ConvertTime(context.FireTimeUtc, _clock.Zone).DateTime;
            var error = failed ? (jobException!.GetBaseException().Message) : null;
            var outcome = await _repository.RecordRunAsync(jobKey, started, failed ? "Failed" : "Success", (int)context.JobRunTime.TotalMilliseconds, error, source, triggeredBy, CancellationToken.None);
            if (outcome is null || !outcome.NotifyOnFailure || string.IsNullOrWhiteSpace(outcome.NotificationEmails)) return;

            var threshold = Math.Max(1, outcome.NotifyAfterFailures);
            if (failed)
            {
                var crossing = outcome.ConsecutiveFailures == threshold;
                var reminder = outcome.ConsecutiveFailures > threshold && (outcome.LastNotifiedAt is null || _clock.Now - outcome.LastNotifiedAt >= RenotifyAfter);
                if (!crossing && !reminder) return;
                await SendAsync(outcome.NotificationEmails!, $"[RRHH] Falló la tarea «{outcome.Name}»",
                    $"<p>La tarea programada <b>{System.Net.WebUtility.HtmlEncode(outcome.Name)}</b> falló {outcome.ConsecutiveFailures} vez/veces seguidas.</p>" +
                    $"<p>Último error: {System.Net.WebUtility.HtmlEncode(Truncate(error, 400))}</p>" +
                    "<p>Revise el detalle en Administración &gt; Sistema &gt; Tareas Programadas.</p>");
                await _repository.MarkNotifiedAsync(jobKey, CancellationToken.None);
            }
            else if (outcome.PreviousFailures >= threshold)
            {
                await SendAsync(outcome.NotificationEmails!, $"[RRHH] Se recuperó la tarea «{outcome.Name}»",
                    $"<p>La tarea programada <b>{System.Net.WebUtility.HtmlEncode(outcome.Name)}</b> volvió a ejecutarse correctamente después de {outcome.PreviousFailures} fallo(s) seguido(s).</p>");
                await _repository.MarkNotifiedAsync(jobKey, CancellationToken.None);
            }
        }
        catch (Exception ex)
        {
            // Registrar el resumen o avisar nunca debe afectar al trabajo ni al programador.
            _logger.LogWarning(ex, "No se pudo registrar el resumen de la ejecución de {Job}.", context.JobDetail.Key.Name);
        }
    }

    private async Task SendAsync(string emails, string subject, string bodyHtml)
    {
        foreach (var to in emails.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            try { await _email.QueueAsync(new EmailSendRequestDto { To = to, Subject = subject, BodyHtml = bodyHtml }, CancellationToken.None); }
            catch (Exception ex) { _logger.LogWarning(ex, "No se pudo encolar el aviso de tarea programada."); }
        }
    }

    private static string Truncate(string? s, int max) => string.IsNullOrEmpty(s) ? "—" : s.Length <= max ? s : s[..max] + "…";
}
