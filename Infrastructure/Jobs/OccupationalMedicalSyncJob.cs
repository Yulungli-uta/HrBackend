using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Sincroniza cada 30 minutos (minutos 15 y 45, 06:00–19:59) las solicitudes del médico ocupacional totalmente aprobadas hacia permisos de HR.
/// Con OCC_MED_SYNC_MODE distinto de ON solo informa lo que haría (modo sombra) y no escribe nada.
/// </summary>
[DisallowConcurrentExecution]
public sealed class OccupationalMedicalSyncJob : BaseJob
{
    private readonly IOccupationalMedicalSyncService _service;
    private readonly ILogger<OccupationalMedicalSyncJob> _logger;

    public OccupationalMedicalSyncJob(
        IOccupationalMedicalSyncService service,
        ILogger<OccupationalMedicalSyncJob> logger,
        IJobExecutionLogService jobExecutionLogService)
        : base(logger, jobExecutionLogService)
    {
        _service = service ?? throw new ArgumentNullException(nameof(service));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    protected override async Task ExecuteJobAsync(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        var result = await _service.RunAsync(cancellationToken);
        _logger.LogInformation("OCC_MED_SYNC {Result}", result);
        ResultSummary = result.ToString();
        NoWorkDone = !result.Aborted && result.Failed == 0 && result.Items.Count == 0;
    }
}
