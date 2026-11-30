using WsUtaSystem.Application.DTOs.OccupationalMedical;

namespace WsUtaSystem.Application.Interfaces.Repositories;

/// <summary>Acceso a datos de las solicitudes del médico ocupacional (origen externo vía sinónimo) y de su vínculo con los permisos de HR.</summary>
public interface IOccupationalMedicalRepository
{
    /// <summary>Todas las solicitudes del origen, con empleado, jefe y médico resueltos por cédula (solo lectura).</summary>
    Task<IReadOnlyList<ExternalMedicalRequestDto>> GetSourceRequestsAsync(CancellationToken ct);

    /// <summary>Vínculos existentes con el estado actual de su permiso.</summary>
    Task<IReadOnlyList<OccMedLinkDto>> GetLinksAsync(CancellationToken ct);

    /// <summary>Fechas de feriados activos entre dos fechas.</summary>
    Task<IReadOnlyList<DateTime>> GetHolidaysAsync(DateTime from, DateTime to, CancellationToken ct);

    /// <summary>Días ya calculados con ausencia (y sus minutos) del empleado en el rango: lo que un permiso nuevo cubriría.</summary>
    Task<(int Days, int Minutes)> GetAbsenceImpactAsync(int employeeId, DateTime from, DateTime to, CancellationToken ct);

    /// <summary>Crea el permiso aprobado y su vínculo en una sola transacción; devuelve el PermissionID.</summary>
    Task<int> CreateApprovedPermissionWithLinkAsync(OccMedPermissionData data, CancellationToken ct);

    /// <summary>Actualiza el permiso vinculado (fechas, horas, estado, justificación) y su vínculo en una sola transacción.</summary>
    Task UpdateLinkedPermissionAsync(long linkId, int permissionId, OccMedPermissionData data, CancellationToken ct);

    /// <summary>Marca revisión del vínculo sin tocar el permiso (solo fecha de sincronización).</summary>
    Task TouchLinkAsync(long linkId, CancellationToken ct);

    /// <summary>true si el permiso fue creado por la sincronización del médico ocupacional (no se puede editar, aprobar, rechazar ni borrar a mano).</summary>
    Task<bool> IsPermissionLinkedAsync(int permissionId, CancellationToken ct);

    /// <summary>Estado de asistencia por permiso según HR.vw_AttendancePendingLeaves (PENDING si IsPending; si no, el estado del marcador).</summary>
    Task<IReadOnlyDictionary<int, string>> GetAttendanceStatesAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct);

    /// <summary>Para los permisos indicados que nacieron de la sincronización, devuelve su N° de solicitud en el sistema del médico.</summary>
    Task<IReadOnlyDictionary<int, int>> GetPermissionOriginsAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct);
}
