using WsUtaSystem.Application.DTOs.ScheduledJobs;

namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>Catálogo de tareas programadas: configuración editable (cron, activa/inactiva, aviso por correo), historial, ejecuciones y ejecución manual.</summary>
public interface IScheduledJobsCatalogService
{
    Task<IReadOnlyList<ScheduledJobInfoDto>> GetJobsAsync(CancellationToken ct = default);

    /// <summary>Tareas que existen en el código y aún no están configuradas en la tabla (disponibles para dar de alta).</summary>
    Task<IReadOnlyList<ScheduledJobDefinitionDto>> GetAvailableAsync(CancellationToken ct = default);

    /// <summary>Da de alta una tarea disponible en el código (horario y nombre editables; nace inactiva salvo que se indique) y la aplica al programador.</summary>
    Task<ScheduledJobInfoDto> CreateAsync(ScheduledJobCreateDto create, CancellationToken ct = default);

    /// <summary>Guarda los cambios, deja el historial y los aplica de inmediato al programador (sin reiniciar). Lanza <see cref="ArgumentException"/> si algún dato no es válido.</summary>
    Task<ScheduledJobInfoDto> UpdateAsync(string jobKey, ScheduledJobUpdateDto update, CancellationToken ct = default);

    /// <summary>Dispara de inmediato un trabajo del catálogo. Lanza <see cref="InvalidOperationException"/> si no se puede (no registrado, requiere parámetros o clave desconocida).</summary>
    Task<ScheduledJobRunResultDto> RunAsync(string jobKey, CancellationToken ct = default);

    Task<PagedResultDto<ScheduledJobExecutionDto>> GetExecutionsAsync(string jobKey, string? status, DateTime? from, DateTime? to, int page, int pageSize, CancellationToken ct = default);
    Task<PagedResultDto<ScheduledJobHistoryDto>> GetHistoryAsync(string jobKey, int page, int pageSize, CancellationToken ct = default);

    /// <summary>Valida un cron y devuelve sus próximas ejecuciones (hora de Ecuador).</summary>
    CronPreviewDto PreviewCron(string expression, int count = 5);

    /// <summary>Alinea el programador de este servidor con la tabla (pausa/reanuda y reprograma). Sin efecto si Quartz está deshabilitado.</summary>
    Task ApplyAllAsync(CancellationToken ct = default);
}
