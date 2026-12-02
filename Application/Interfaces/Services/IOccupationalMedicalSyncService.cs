using WsUtaSystem.Application.DTOs.OccupationalMedical;

namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>Sincroniza las solicitudes del médico ocupacional totalmente aprobadas hacia permisos de HR (solo lectura del origen).</summary>
public interface IOccupationalMedicalSyncService
{
    /// <summary>
    /// Ejecuta una pasada. Con OCC_MED_SYNC_MODE distinto de ON (modo sombra) no escribe nada: solo devuelve lo que haría y su impacto en ausencias.
    /// </summary>
    Task<OccMedSyncResultDto> RunAsync(CancellationToken ct = default) => RunAsync(new OccMedRunRequestDto(), ct);

    /// <summary>Pasada manual con rango de fechas (solicitudes cuyo período se cruza con el rango) y opción de solo simular.</summary>
    Task<OccMedSyncResultDto> RunAsync(OccMedRunRequestDto request, CancellationToken ct = default);

    /// <summary>true si el permiso nació de la sincronización y por tanto no se puede editar, aprobar, rechazar ni borrar a mano.</summary>
    Task<bool> IsLinkedPermissionAsync(int permissionId, CancellationToken ct = default);

    /// <summary>Solicitudes del médico ocupacional que aún no están aprobadas por jefe y médico (solo lectura, paginado, más recientes primero).</summary>
    Task<OccMedListedPageDto> GetListedRequestsAsync(int page, int pageSize, CancellationToken ct = default);

    /// <summary>Estado de procesamiento en asistencia (OK | NA | REVIEW | PENDING | NONE) de los permisos indicados.</summary>
    Task<IReadOnlyDictionary<int, string>> GetAttendanceStatesAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct = default);

    /// <summary>Solicitudes en trámite (no aprobadas por completo) del empleado indicado, para su lista personal de permisos.</summary>
    Task<IReadOnlyList<OccMedListedRequestDto>> GetListedForEmployeeAsync(int employeeId, CancellationToken ct = default);

    /// <summary>Origen de los permisos indicados: los que vienen del sistema del médico ocupacional con su N° de solicitud.</summary>
    Task<IReadOnlyDictionary<int, int>> GetPermissionOriginsAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct = default);
}
