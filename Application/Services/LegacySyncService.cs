using WsUtaSystem.Application.DTOs.LegacySync;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Application.Services;

/// <summary>
/// Sincronización continua con el sistema legado. La anti-duplicación vive en los procedimientos (solo INSERT, candado exclusivo, verificaciones y
/// reversión ante cualquier discrepancia); este servicio decide el modo (ON/OFF), la ventana de lectura y reprocesa los días afectados.
/// </summary>
public sealed class LegacySyncService : ILegacySyncService
{
    public const string PunchModeParameter = "LEGACY_PUNCH_SYNC_MODE";
    public const string LeaveModeParameter = "LEGACY_LEAVE_SYNC_MODE";
    private const string PunchWindowParameter = "LEGACY_PUNCH_WINDOW_DAYS";
    private const string LeaveWindowParameter = "LEGACY_LEAVE_WINDOW_DAYS";
    private const int DefaultPunchWindowDays = 1;
    private const int DefaultLeaveWindowDays = 1;
    private const int MaxPunchRangeDays = 120;
    private const int MaxLeaveRangeDays = 800;

    private readonly ILegacySyncRepository _repository;
    private readonly IParametersRepository _parameters;
    private readonly IAppClock _clock;
    private readonly IAttendanceReprocessService _attendanceReprocess;
    private readonly ILogger<LegacySyncService> _logger;

    public LegacySyncService(
        ILegacySyncRepository repository,
        IParametersRepository parameters,
        IAppClock clock,
        IAttendanceReprocessService attendanceReprocess,
        ILogger<LegacySyncService> logger)
    {
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _parameters = parameters ?? throw new ArgumentNullException(nameof(parameters));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _attendanceReprocess = attendanceReprocess ?? throw new ArgumentNullException(nameof(attendanceReprocess));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    public async Task<LegacyPunchSyncResultDto> SyncPunchesAsync(LegacySyncRunRequestDto request, CancellationToken ct = default)
    {
        request ??= new LegacySyncRunRequestDto();
        var today = _clock.Today;
        // Manual: decide quien pulsa (Simular / Ejecutar). Automático: decide el modo guardado.
        var apply = !request.SimulateOnly && (request.Manual || await IsOnAsync(PunchModeParameter, ct));
        var window = await GetWindowAsync(PunchWindowParameter, DefaultPunchWindowDays, 1, 15, ct);
        // Solo "hasta" sin "desde": se sincroniza ese único día (antes el desde por defecto quedaba posterior y daba error).
        var fromDay = request.FromDate ?? request.ToDate ?? today.AddDays(-window);
        // Sin fechas (tarea programada o ejecución sin rango) se sincroniza hasta AYER: el día en curso aún se está registrando.
        var toDay = request.ToDate ?? (request.FromDate is null ? today.AddDays(-1) : null);
        ValidateRange(fromDay, toDay, today, MaxPunchRangeDays, "picadas");
        var from = fromDay.ToDateTime(TimeOnly.MinValue);
        DateTime? rangeTo = toDay?.ToDateTime(TimeOnly.MinValue);

        var (summary, affected) = await _repository.SyncPunchesAsync(from, rangeTo, apply, ct);
        var result = new LegacyPunchSyncResultDto { Mode = apply ? "ON" : "OFF", Summary = summary, FromDate = from, ToDate = rangeTo };

        if (summary.Status == "LOCKED")
        {
            _logger.LogInformation("LEGACY_PUNCH_SYNC omitida: otra ejecución tiene el candado.");
            return result;
        }

        if (summary.Status == "NO_SOURCE")
        {
            // Origen detenido: se informa como fallo para que la tarea avise por correo.
            throw new InvalidOperationException($"El biométrico legado no devolvió picadas desde {from:yyyy-MM-dd}: ¿dejó de actualizarse?");
        }

        if (summary.Status != "APPLIED")
            return result;

        var yesterday = _clock.Today.AddDays(-1).ToDateTime(TimeOnly.MinValue);
        foreach (var item in affected)
        {
            ct.ThrowIfCancellationRequested();
            var to = item.ToDate.Date > yesterday ? yesterday : item.ToDate.Date;
            if (to < item.FromDate.Date)
            {
                result.ReprocessSkipped++;
                continue;
            }

            try
            {
                if (await _attendanceReprocess.ReprocessRangeAsync(item.EmployeeId, item.FromDate.Date, to, "Sincronización de picadas del legado", ct))
                    result.ReprocessedEmployees++;
                else
                    result.ReprocessSkipped++;
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                result.ReprocessFailed++;
                _logger.LogError(ex, "Falló el reproceso tras sincronizar picadas. EmployeeId={EmployeeId} {From:yyyy-MM-dd}..{To:yyyy-MM-dd}", item.EmployeeId, item.FromDate, to);
            }
        }

        return result;
    }

    public async Task<LegacyLeaveSyncResultDto> SyncLeavesAsync(LegacySyncRunRequestDto request, CancellationToken ct = default)
    {
        request ??= new LegacySyncRunRequestDto();
        var today = _clock.Today;
        var apply = !request.SimulateOnly && (request.Manual || await IsOnAsync(LeaveModeParameter, ct));
        var window = await GetWindowAsync(LeaveWindowParameter, DefaultLeaveWindowDays, 1, 400, ct);
        var fromDay = request.FromDate ?? request.ToDate ?? today.AddDays(-window);
        // Sin fechas (tarea programada o ejecución sin rango) se sincroniza hasta AYER, igual que las picadas.
        var toDay = request.ToDate ?? (request.FromDate is null ? today.AddDays(-1) : null);
        ValidateRange(fromDay, toDay, null, MaxLeaveRangeDays, "permisos y vacaciones");
        var from = fromDay.ToDateTime(TimeOnly.MinValue);
        DateTime? rangeTo = toDay?.ToDateTime(TimeOnly.MinValue);

        var summary = await _repository.SyncLeavesAsync(from, rangeTo, apply, ct);
        if (summary.Status == "NO_SOURCE")
            throw new InvalidOperationException($"El sistema legado no devolvió permisos desde {from:yyyy-MM-dd}: ¿dejó de actualizarse?");

        return new LegacyLeaveSyncResultDto { Mode = apply ? "ON" : "OFF", Summary = summary, FromDate = from, ToDate = rangeTo };
    }

    /// <summary>Rango válido: desde ≤ hasta, sin fechas futuras cuando <paramref name="noFutureBeyond"/> se indica y sin exceder el tope de días.</summary>
    private static void ValidateRange(DateOnly from, DateOnly? to, DateOnly? noFutureBeyond, int maxDays, string what)
    {
        if (to is { } end && end < from)
            throw new ArgumentException("La fecha desde debe ser menor o igual a la fecha hasta.");
        if (noFutureBeyond is { } today && (from > today || (to is { } e && e > today)))
            throw new ArgumentException($"Las {what} no admiten fechas futuras.");
        var last = to ?? noFutureBeyond;
        if (last is { } l && l.DayNumber - from.DayNumber + 1 > maxDays)
            throw new ArgumentException($"El rango de {what} no puede superar {maxDays} días.");
    }

    private async Task<bool> IsOnAsync(string name, CancellationToken ct) =>
        string.Equals((await GetValueAsync(name, ct))?.Trim(), "ON", StringComparison.OrdinalIgnoreCase);

    private async Task<int> GetWindowAsync(string name, int fallback, int min, int max, CancellationToken ct) =>
        int.TryParse(await GetValueAsync(name, ct), out var value) ? Math.Clamp(value, min, max) : fallback;

    private async Task<string?> GetValueAsync(string name, CancellationToken ct) =>
        (await _parameters.GetByNameAsync(name, ct)).FirstOrDefault(p => p.IsActive)?.Pvalues;
}
