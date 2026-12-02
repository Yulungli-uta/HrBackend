using WsUtaSystem.Application.DTOs.LegacySync;

namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>Sincroniza con el sistema legado (en uso en paralelo) las picadas del biométrico y los permisos/vacaciones aprobados, sin duplicar.</summary>
public interface ILegacySyncService
{
    /// <summary>
    /// Una pasada de picadas. Con LEGACY_PUNCH_SYNC_MODE distinto de ON solo simula (no escribe). Con ON inserta las picadas nuevas y reprocesa
    /// la asistencia de los empleados y días afectados (el reproceso respeta ATT_REPROCESS_MODE).
    /// </summary>
    Task<LegacyPunchSyncResultDto> SyncPunchesAsync(CancellationToken ct = default) => SyncPunchesAsync(new LegacySyncRunRequestDto(), ct);

    /// <summary>Pasada manual con rango de fechas elegido (el tope hacia atrás es de 120 días; no admite fechas futuras) y opción de solo simular.</summary>
    Task<LegacyPunchSyncResultDto> SyncPunchesAsync(LegacySyncRunRequestDto request, CancellationToken ct = default);

    /// <summary>Una pasada de permisos y vacaciones. Con LEGACY_LEAVE_SYNC_MODE distinto de ON solo simula. Los registros nuevos los toma el reproceso por marcador.</summary>
    Task<LegacyLeaveSyncResultDto> SyncLeavesAsync(CancellationToken ct = default) => SyncLeavesAsync(new LegacySyncRunRequestDto(), ct);

    /// <summary>Pasada manual con rango de fechas elegido (hasta 800 días) y opción de solo simular.</summary>
    Task<LegacyLeaveSyncResultDto> SyncLeavesAsync(LegacySyncRunRequestDto request, CancellationToken ct = default);
}
