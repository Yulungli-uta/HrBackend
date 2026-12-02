using WsUtaSystem.Application.DTOs.LegacySync;

namespace WsUtaSystem.Application.Interfaces.Repositories;

/// <summary>Acceso a los procedimientos de sincronización con el sistema legado (picadas y permisos/vacaciones).</summary>
public interface ILegacySyncRepository
{
    /// <summary>Ejecuta HR.sp_SyncLegacyPunches. Con <paramref name="apply"/> = false simula y revierte.</summary>
    Task<(LegacyPunchSyncRowDto Summary, IReadOnlyList<LegacyPunchAffectedDto> Affected)> SyncPunchesAsync(DateTime fromDate, DateTime? toDate, bool apply, CancellationToken ct);

    /// <summary>Ejecuta HR.sp_SyncLegacyLeaves. Con <paramref name="apply"/> = false simula y revierte.</summary>
    Task<LegacyLeaveSyncRowDto> SyncLeavesAsync(DateTime fromDate, DateTime? toDate, bool apply, CancellationToken ct);
}
