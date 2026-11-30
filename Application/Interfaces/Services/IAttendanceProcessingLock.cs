namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>
/// Candado único de asistencia. Los procedimientos del cruce de picadas (HR.sp_ProcessAttendance*) no usan bloqueos y
/// BaseDay hace MERGE/DELETE sin transacción: dos corridas simultáneas sobre el mismo empleado y día pueden duplicar o
/// bloquear filas. Todo proceso que reprocese asistencia (tarea de las 07:00, reproceso por cambios tardíos,
/// sincronización médica, reconciliación, botones manuales) debe tomar este candado.
/// </summary>
public interface IAttendanceProcessingLock
{
    /// <summary>
    /// Espera hasta <paramref name="timeout"/> el candado de asistencia. Liberar con <c>DisposeAsync</c>.
    /// Lanza <see cref="TimeoutException"/> si no se obtiene a tiempo.
    /// </summary>
    Task<IAsyncDisposable> AcquireAsync(TimeSpan timeout, CancellationToken ct = default);
}
