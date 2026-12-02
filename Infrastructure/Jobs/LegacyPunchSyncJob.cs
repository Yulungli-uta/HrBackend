using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Trae a HR las picadas nuevas del biométrico legado (que sigue en uso en paralelo) sin duplicar y reprocesa los días afectados.
/// Con LEGACY_PUNCH_SYNC_MODE distinto de ON solo simula e informa lo que insertaría.
/// </summary>
[ScheduledJob("LegacyPunchSyncJob", "Sincronización de picadas del biométrico legado", "Asistencia",
    Description = "Trae a HR las picadas nuevas del biométrico legado (solo inserta, sin duplicar) y reprocesa los días afectados.",
    DefaultCron = "0 0 6 * * ?", ModeParameter = "LEGACY_PUNCH_SYNC_MODE")]
[DisallowConcurrentExecution]
public sealed class LegacyPunchSyncJob : BaseJob
{
    private readonly ILegacySyncService _service;
    private readonly ILogger<LegacyPunchSyncJob> _logger;

    public LegacyPunchSyncJob(ILegacySyncService service, ILogger<LegacyPunchSyncJob> logger, IJobExecutionLogService jobExecutionLogService)
        : base(logger, jobExecutionLogService)
    {
        _service = service ?? throw new ArgumentNullException(nameof(service));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    protected override async Task ExecuteJobAsync(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        var result = await _service.SyncPunchesAsync(cancellationToken);
        _logger.LogInformation("LEGACY_PUNCH_SYNC {Result}", result);
        ResultSummary = result.ToString();
        // Cada 15 minutos, sin nada nuevo (o solo simulando) la pasada no se registra en el log.
        NoWorkDone = result.ReprocessFailed == 0 && (result.Mode == "OFF" || result.Summary.Inserted == 0);
    }
}
