using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Trae a HR los permisos y vacaciones aprobados nuevos del sistema legado (en uso en paralelo) sin duplicar. Los registros nuevos nacen sin marcador de
/// asistencia y el reproceso (cada 5 minutos) los toma. Con LEGACY_LEAVE_SYNC_MODE distinto de ON solo simula e informa.
/// </summary>
[ScheduledJob("LegacyLeaveSyncJob", "Sincronización de permisos y vacaciones del legado", "Permisos",
    Description = "Trae a HR los permisos y vacaciones aprobados nuevos del sistema legado (solo inserta, sin duplicar).",
    DefaultCron = "0 30 6 * * ?", ModeParameter = "LEGACY_LEAVE_SYNC_MODE")]
[DisallowConcurrentExecution]
public sealed class LegacyLeaveSyncJob : BaseJob
{
    private readonly ILegacySyncService _service;
    private readonly ILogger<LegacyLeaveSyncJob> _logger;

    public LegacyLeaveSyncJob(ILegacySyncService service, ILogger<LegacyLeaveSyncJob> logger, IJobExecutionLogService jobExecutionLogService)
        : base(logger, jobExecutionLogService)
    {
        _service = service ?? throw new ArgumentNullException(nameof(service));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    protected override async Task ExecuteJobAsync(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        var result = await _service.SyncLeavesAsync(cancellationToken);
        _logger.LogInformation("LEGACY_LEAVE_SYNC {Result}", result);
        ResultSummary = result.ToString();
        NoWorkDone = result.Mode == "OFF" || (result.Summary.InsertedPermissions == 0 && result.Summary.InsertedVacations == 0);
    }
}
