namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>
/// Candado entre servidores para las tareas programadas: aunque haya varias instancias del backend (por ejemplo el entorno de desarrollo y el de
/// producción, que comparten la BD), una misma tarea no puede ejecutarse en dos lugares a la vez.
/// </summary>
public interface IJobDistributedLock
{
    /// <summary>Intenta tomar el candado de <paramref name="resource"/> para la ejecución <paramref name="ownerId"/>. Devuelve false si otra instancia ya lo tiene.</summary>
    Task<bool> TryAcquireAsync(string ownerId, string resource, CancellationToken ct = default);

    /// <summary>Libera el candado tomado por <paramref name="ownerId"/> (no hace nada si no tenía ninguno).</summary>
    Task ReleaseAsync(string ownerId);
}
