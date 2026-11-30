using WsUtaSystem.Application.DTOs.AttendanceReprocess;

namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>Conciliación de la asistencia contra permisos y vacaciones: detecta, sin corregir, efectos huérfanos o faltantes.</summary>
public interface IAttendanceReconciliationService
{
    /// <summary>Compara los últimos <c>ATT_REPROCESS_MAX_DAYS</c> días vencidos. Solo informa (no modifica datos).</summary>
    Task<AttendanceReconciliationResultDto> RunAsync(CancellationToken ct = default);
}
