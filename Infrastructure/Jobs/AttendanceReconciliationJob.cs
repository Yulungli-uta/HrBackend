using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>Conciliación mensual (día 1, 03:00) de la asistencia contra permisos y vacaciones. Solo informa; no corrige.</summary>
[DisallowConcurrentExecution]
public sealed class AttendanceReconciliationJob : BaseJob
{
    private readonly IAttendanceReconciliationService _service;

    public AttendanceReconciliationJob(
        IAttendanceReconciliationService service,
        ILogger<AttendanceReconciliationJob> logger,
        IJobExecutionLogService jobExecutionLogService)
        : base(logger, jobExecutionLogService)
    {
        _service = service ?? throw new ArgumentNullException(nameof(service));
    }

    protected override async Task ExecuteJobAsync(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        var result = await _service.RunAsync(cancellationToken);
        ResultSummary = result.ToString();
    }
}
