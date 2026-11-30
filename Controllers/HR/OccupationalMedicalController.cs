using Microsoft.AspNetCore.Mvc;
using WsUtaSystem.Application.Common.Interfaces;
using WsUtaSystem.Application.DTOs.OccupationalMedical;
using WsUtaSystem.Application.Interfaces.Services;
using WsUtaSystem.Infrastructure.Security;

namespace WsUtaSystem.Controllers.HR;

/// <summary>Consulta de solicitudes del médico ocupacional en trámite y del estado de asistencia de los permisos (solo lectura).</summary>
[ApiController]
[Route("occupational-medical")]
public sealed class OccupationalMedicalController : ControllerBase
{
    private readonly IOccupationalMedicalSyncService _service;
    private readonly ICurrentUserService _currentUser;

    public OccupationalMedicalController(IOccupationalMedicalSyncService service, ICurrentUserService currentUser)
    {
        _currentUser = currentUser ?? throw new ArgumentNullException(nameof(currentUser));
        _service = service ?? throw new ArgumentNullException(nameof(service));
    }

    /// <summary>Solicitudes que aún no tienen aprobación completa de jefe y médico (paginado; sin cédula ni datos clínicos).</summary>
    [HttpGet("pending-requests")]
    [RequirePermission("PERMISSIONS_LICENSES.READ")]
    public async Task<ActionResult<OccMedListedPageDto>> GetPendingRequests([FromQuery] int page = 1, [FromQuery] int pageSize = 20, CancellationToken ct = default) =>
        Ok(await _service.GetListedRequestsAsync(page, pageSize, ct));

    /// <summary>Estado de procesamiento en asistencia de hasta 500 permisos (PENDING, OK, NA, REVIEW o NONE).</summary>
    [HttpGet("attendance-status")]
    [RequirePermission("PERMISSIONS_LICENSES.READ")]
    public async Task<ActionResult<IReadOnlyDictionary<int, string>>> GetAttendanceStatus([FromQuery] int[] ids, CancellationToken ct = default) =>
        Ok(await _service.GetAttendanceStatesAsync(ids, ct));

    /// <summary>
    /// Origen de hasta 500 permisos: devuelve solo los que provienen del sistema del médico ocupacional (clave = ID de permiso en HR,
    /// valor = N° de solicitud en ese sistema). Los demás no aparecen en la respuesta (son propios de HR).
    /// </summary>
    [HttpGet("permission-origins")]
    [RequirePermission("PERMISSIONS_LICENSES.READ")]
    public async Task<ActionResult<IReadOnlyDictionary<int, int>>> GetPermissionOrigins([FromQuery] int[] ids, CancellationToken ct = default) =>
        Ok(await _service.GetPermissionOriginsAsync(ids, ct));

    /// <summary>Solicitudes en trámite del empleado autenticado (para unificarlas con su lista personal de permisos).</summary>
    [HttpGet("my-requests")]
    [RequirePermission("PERMISSIONS_LICENSES.READ")]
    public async Task<ActionResult<IReadOnlyList<OccMedListedRequestDto>>> GetMyRequests(CancellationToken ct = default)
    {
        if (_currentUser.EmployeeId is not int employeeId)
            return Ok(Array.Empty<OccMedListedRequestDto>());
        return Ok(await _service.GetListedForEmployeeAsync(employeeId, ct));
    }
}
