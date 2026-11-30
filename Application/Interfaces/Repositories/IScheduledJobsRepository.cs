using WsUtaSystem.Application.DTOs.ScheduledJobs;

namespace WsUtaSystem.Application.Interfaces.Repositories;

/// <summary>Acceso a HR.tbl_ScheduledJobs (configuración de tareas), su historial de cambios y el log de ejecuciones.</summary>
public interface IScheduledJobsRepository
{
    Task<IReadOnlyList<ScheduledJobRecord>> GetAllAsync(CancellationToken ct);
    Task<ScheduledJobRecord?> GetByKeyAsync(string jobKey, CancellationToken ct);

    /// <summary>Crea la fila de una tarea disponible en el código y deja el renglón «Alta» en el historial. Lanza <see cref="InvalidOperationException"/> si la clave ya existe.</summary>
    Task<ScheduledJobRecord> CreateAsync(ScheduledJobDefinitionDto definition, ScheduledJobCreateDto create, int? userId, CancellationToken ct);

    /// <summary>
    /// Aplica los cambios y deja un renglón de historial por cada campo modificado, en una sola transacción. Lanza
    /// <see cref="InvalidOperationException"/> si el sello de concurrencia ya no coincide (otra persona editó la tarea).
    /// </summary>
    Task<ScheduledJobRecord> UpdateAsync(string jobKey, ScheduledJobUpdateDto update, int? userId, string concurrencyStamp, CancellationToken ct);

    /// <summary>Registra el resumen de una ejecución (atómico) y devuelve lo necesario para decidir el aviso por correo.</summary>
    Task<ScheduledJobRunOutcome?> RecordRunAsync(string jobKey, DateTime startedAt, string status, int? durationMs, string? errorMessage, string source, int? triggeredBy, CancellationToken ct);

    /// <summary>Marca que el sincronizador o el trabajo evaluó la tarea (sin ejecución registrada).</summary>
    Task TouchEvaluatedAsync(string jobKey, CancellationToken ct);

    Task MarkNotifiedAsync(string jobKey, CancellationToken ct);

    Task<PagedResultDto<ScheduledJobExecutionDto>> GetExecutionsAsync(string jobKey, string? status, DateTime? from, DateTime? to, int page, int pageSize, CancellationToken ct);
    Task<PagedResultDto<ScheduledJobHistoryDto>> GetHistoryAsync(string jobKey, int page, int pageSize, CancellationToken ct);
}
