using WsUtaSystem.Application.DTOs.AttendanceReprocess;

namespace WsUtaSystem.Application.Interfaces.Repositories;

/// <summary>Acceso a datos del reproceso de asistencia (vista HR.vw_AttendancePendingLeaves y marcador AttendanceProcessed).</summary>
public interface IAttendanceReprocessRepository
{
    /// <summary>Cantidad de permisos/vacaciones pendientes con días ya vencidos.</summary>
    Task<int> CountPendingAsync(CancellationToken ct);

    /// <summary>Pendientes con días ya vencidos, los más recientes primero.</summary>
    Task<IReadOnlyList<PendingAttendanceLeaveDto>> GetPendingAsync(int limit, CancellationToken ct);

    Task<AttendanceRangeInfoDto> GetRangeInfoAsync(int employeeId, DateTime from, DateTime to, CancellationToken ct);

    /// <summary>
    /// Marca un registro como procesado. <paramref name="state"/> = OK | NA | REVIEW. Solo escribe si la huella sigue siendo la
    /// misma (si el registro cambió mientras se procesaba, queda pendiente). Devuelve las filas actualizadas.
    /// </summary>
    Task<int> MarkAsync(string sourceType, int sourceId, string state, string fingerprint, CancellationToken ct);

    /// <summary>Planes pendientes con días vencidos (vacío si el script 76 aún no está aplicado).</summary>
    Task<IReadOnlyList<PendingAttendancePlanDto>> GetPendingPlansAsync(int limit, CancellationToken ct);

    /// <summary>Empleados de una planificación de tiempo (T).</summary>
    Task<IReadOnlyList<int>> GetTimePlanEmployeeIdsAsync(int planId, CancellationToken ct);

    /// <summary>Días del rango con recuperación aplicada en cualquier empleado.</summary>
    Task<int> CountRecoveryDaysAnyEmployeeAsync(DateTime from, DateTime to, CancellationToken ct);

    /// <summary>Marca un plan (M/T) igual que <see cref="MarkAsync"/>.</summary>
    Task<int> MarkPlanAsync(string sourceType, int sourceId, string state, string fingerprint, CancellationToken ct);

    /// <summary>Cuenta diferencias entre la asistencia calculada y los permisos/vacaciones vigentes del rango (solo lectura).</summary>
    Task<AttendanceReconciliationResultDto> ReconcileAsync(DateTime from, DateTime to, CancellationToken ct);
}
