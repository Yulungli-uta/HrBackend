using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Reproceso de asistencia por cambios tardíos en permisos y vacaciones (aprobados, editados, rechazados o cancelados
/// después de que el cruce ya calculó esos días). Corre cada 5 minutos: toma los registros pendientes de
/// <c>HR.vw_AttendancePendingLeaves</c> y reprocesa solo el empleado y las fechas afectadas, bajo el candado único de
/// asistencia. Con ATT_REPROCESS_MODE = OFF (valor inicial) solo informa cuántos hay pendientes y no reprocesa nada.
/// </summary>
[DisallowConcurrentExecution]
public sealed class AttendanceReprocessJob : BaseJob
{
    private readonly IAttendanceReprocessService _service;
    private readonly ILogger<AttendanceReprocessJob> _logger;

    public AttendanceReprocessJob(
        IAttendanceReprocessService service,
        ILogger<AttendanceReprocessJob> logger,
        IJobExecutionLogService jobExecutionLogService)
        : base(logger, jobExecutionLogService)
    {
        _service = service ?? throw new ArgumentNullException(nameof(service));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    protected override async Task ExecuteJobAsync(IJobExecutionContext context, CancellationToken cancellationToken)
    {
        var result = await _service.RunPendingAsync(cancellationToken);
        _logger.LogInformation("ATTENDANCE_REPROCESS {Result}", result);
        ResultSummary = result.ToString();
        // Sin pendientes (o solo informando en modo OFF) la pasada no se registra en el log: serían 288 filas diarias sin información.
        NoWorkDone = result.Failed == 0 && (result.Mode == "OFF" || (result.Pending == 0 && result.PendingPlans == 0));
    }
}
