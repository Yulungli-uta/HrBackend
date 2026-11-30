using WsUtaSystem.Application.DTOs.AttendanceReprocess;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Application.Services;

/// <summary>
/// Conciliación de asistencia (primer día de cada mes). Es solo un INFORME: no corrige nada. Las diferencias que aparezcan se revisan a mano
/// o se reprocesan con el reproceso por empleado; así no se tocan datos que ya pudieron servir a descuentos o subsidios del mes.
/// </summary>
public sealed class AttendanceReconciliationService : IAttendanceReconciliationService
{
    private const int DefaultDays = 60;

    private readonly IAttendanceReprocessRepository _repository;
    private readonly IParametersRepository _parameters;
    private readonly IAppClock _clock;
    private readonly ILogger<AttendanceReconciliationService> _logger;

    public AttendanceReconciliationService(
        IAttendanceReprocessRepository repository,
        IParametersRepository parameters,
        IAppClock clock,
        ILogger<AttendanceReconciliationService> logger)
    {
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _parameters = parameters ?? throw new ArgumentNullException(nameof(parameters));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    public async Task<AttendanceReconciliationResultDto> RunAsync(CancellationToken ct = default)
    {
        var raw = (await _parameters.GetByNameAsync(AttendanceReprocessService.MaxDaysParameter, ct)).FirstOrDefault(p => p.IsActive)?.Pvalues;
        var days = int.TryParse(raw, out var d) && d > 0 ? d : DefaultDays;
        var today = _clock.Today.ToDateTime(TimeOnly.MinValue);

        var result = await _repository.ReconcileAsync(today.AddDays(-days), today.AddDays(-1), ct);
        result.PendingLeaves = await _repository.CountPendingAsync(ct);
        result.PendingPlans = (await _repository.GetPendingPlansAsync(1000, ct)).Count;

        if (result.Total > 0 || result.PendingLeaves > 0 || result.PendingPlans > 0)
            _logger.LogWarning("ATTENDANCE_RECONCILIATION diferencias detectadas (solo informe): {Result}", result);
        else
            _logger.LogInformation("ATTENDANCE_RECONCILIATION sin diferencias: {Result}", result);
        return result;
    }
}
