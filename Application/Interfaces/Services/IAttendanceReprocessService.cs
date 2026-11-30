using WsUtaSystem.Application.DTOs.AttendanceReprocess;

namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>
/// Reproceso de asistencia por cambios tardíos en permisos y vacaciones (aprobados, editados, rechazados o cancelados
/// después de que el cruce de picadas ya calculó esos días). Detecta los pendientes con la vista
/// <c>HR.vw_AttendancePendingLeaves</c> (huella en la columna AttendanceProcessed) y reprocesa solo el empleado y las
/// fechas afectadas. Parámetros: ATT_REPROCESS_MODE (OFF solo informa / ON reprocesa), ATT_REPROCESS_MAX_DAYS (60) y
/// ATT_REPROCESS_BATCH (50).
/// </summary>
public interface IAttendanceReprocessService
{
    /// <summary>Una corrida: en modo OFF solo cuenta los pendientes; en ON reprocesa hasta ATT_REPROCESS_BATCH registros.</summary>
    Task<AttendanceReprocessResultDto> RunPendingAsync(CancellationToken ct = default);

    /// <summary>Modo vigente, total de pendientes y los primeros <paramref name="limit"/> (para la consulta de RRHH).</summary>
    Task<(string Mode, int PendingCount, IReadOnlyList<PendingAttendanceLeaveDto> Items)> GetPendingPreviewAsync(int limit, CancellationToken ct = default);

    /// <summary>
    /// Reprocesa de inmediato un empleado y un rango de fechas (por ejemplo al BORRAR un permiso, que no deja registro que marcar).
    /// Respeta el modo (OFF no hace nada), el tope de días y la protección de recuperación. Devuelve si se reprocesó.
    /// </summary>
    Task<bool> ReprocessRangeAsync(int employeeId, DateTime from, DateTime to, string reason, CancellationToken ct = default);
}
