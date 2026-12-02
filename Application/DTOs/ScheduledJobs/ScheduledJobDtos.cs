namespace WsUtaSystem.Application.DTOs.ScheduledJobs;

/// <summary>Una tarea programada del sistema con su configuración, estado de registro y última ejecución.</summary>
public sealed class ScheduledJobInfoDto
{
    /// <summary>Clave del trabajo en el programador (se usa para ejecutarlo manualmente).</summary>
    public string Key { get; set; } = "";
    public string Name { get; set; } = "";
    public string Description { get; set; } = "";
    /// <summary>Grupo funcional: Asistencia, Vacaciones, Contratos, Permisos, Integraciones.</summary>
    public string Category { get; set; } = "";
    /// <summary>Expresión cron (formato Quartz) o nula si es solo manual.</summary>
    public string? CronExpression { get; set; }
    /// <summary>Texto legible del horario.</summary>
    public string Schedule { get; set; } = "";
    public string TimeZoneId { get; set; } = "";
    public int MinIntervalSeconds { get; set; }
    public bool IsEnabled { get; set; }
    public bool IsCritical { get; set; }
    /// <summary>true si el programador del entorno actual tiene registrado este trabajo (Quartz:EnableJobs).</summary>
    public bool Registered { get; set; }
    /// <summary>true si se puede ejecutar ya desde la pantalla (registrado y sin parámetros obligatorios).</summary>
    public bool CanRunManually { get; set; }
    public string? ManualNote { get; set; }
    /// <summary>Modo de operación (ON/OFF) para las tareas que lo tienen.</summary>
    public string? Mode { get; set; }
    public DateTime? NextRunAt { get; set; }
    public DateTime? LastRunAt { get; set; }
    public string? LastRunStatus { get; set; }
    public long? LastDurationMs { get; set; }
    public string? LastError { get; set; }
    public string? LastRunSource { get; set; }
    public DateTime? LastSuccessAt { get; set; }
    public int ConsecutiveFailures { get; set; }
    public DateTime? ActivatedAt { get; set; }
    public int? ActivatedBy { get; set; }
    public DateTime? DeactivatedAt { get; set; }
    public int? DeactivatedBy { get; set; }
    public string? DeactivationReason { get; set; }
    public string? Observations { get; set; }
    public bool NotifyOnFailure { get; set; }
    public int NotifyAfterFailures { get; set; }
    public string? NotificationEmails { get; set; }
    public DateTime? LastNotifiedAt { get; set; }
    /// <summary>Sello de concurrencia: se devuelve tal cual al guardar para detectar ediciones simultáneas.</summary>
    public string ConcurrencyStamp { get; set; } = "";
}

/// <summary>Cambios que el administrador puede hacer a una tarea (horario, estado, observación y correo de aviso).</summary>
public sealed class ScheduledJobUpdateDto
{
    /// <summary>Cron Quartz; vacío o nulo = solo manual.</summary>
    public string? CronExpression { get; set; }
    public bool IsEnabled { get; set; }
    /// <summary>Modo de la tarea (ON escribe / OFF solo informa). Nulo = no cambia; solo aplica a tareas con parámetro de modo.</summary>
    public string? Mode { get; set; }
    public string? Observations { get; set; }
    public bool NotifyOnFailure { get; set; }
    public int NotifyAfterFailures { get; set; } = 1;
    /// <summary>Uno o varios correos separados por ';'.</summary>
    public string? NotificationEmails { get; set; }
    /// <summary>Motivo del cambio (obligatorio al inactivar o al cambiar el horario de una tarea crítica).</summary>
    public string? Reason { get; set; }
    /// <summary>Confirmación reforzada para cambiar o inactivar una tarea crítica.</summary>
    public bool ConfirmCritical { get; set; }
    public string ConcurrencyStamp { get; set; } = "";
}

public sealed class ScheduledJobRunResultDto
{
    public string Key { get; set; } = "";
    public bool Accepted { get; set; }
    public string Message { get; set; } = "";
}

/// <summary>Una ejecución registrada en HR.tbl_JobExecutionLog.</summary>
public sealed class ScheduledJobExecutionDto
{
    public long Id { get; set; }
    public DateTime StartedAt { get; set; }
    public DateTime? FinishedAt { get; set; }
    public string Status { get; set; } = "";
    public string Source { get; set; } = "";
    public int? TriggeredBy { get; set; }
    public int? DurationMs { get; set; }
    public string? ResultSummary { get; set; }
    public string? ErrorMessage { get; set; }
}

/// <summary>Un cambio de configuración de una tarea.</summary>
public sealed class ScheduledJobHistoryDto
{
    public long Id { get; set; }
    public DateTime ChangedAt { get; set; }
    public int? ChangedBy { get; set; }
    public string FieldName { get; set; } = "";
    public string? OldValue { get; set; }
    public string? NewValue { get; set; }
    public string? Reason { get; set; }
}

public sealed class PagedResultDto<T>
{
    public int Total { get; set; }
    public int Page { get; set; }
    public int PageSize { get; set; }
    public IReadOnlyList<T> Items { get; set; } = Array.Empty<T>();
}

public sealed class CronPreviewDto
{
    public bool Valid { get; set; }
    public string? Error { get; set; }
    /// <summary>Próximas ejecuciones (hora de Ecuador).</summary>
    public IReadOnlyList<DateTime> NextRuns { get; set; } = Array.Empty<DateTime>();
}

/// <summary>Fila completa de HR.tbl_ScheduledJobs (uso interno del repositorio y del servicio).</summary>
public sealed class ScheduledJobRecord
{
    public int JobId { get; set; }
    public string JobKey { get; set; } = "";
    public string Name { get; set; } = "";
    public string Category { get; set; } = "";
    public string? Description { get; set; }
    public string? CronExpression { get; set; }
    public string TimeZoneId { get; set; } = "America/Guayaquil";
    public int MinIntervalSeconds { get; set; }
    public bool IsEnabled { get; set; }
    public bool IsCritical { get; set; }
    public string? ModeParameter { get; set; }
    public string? ManualBlockedReason { get; set; }
    public DateTime? ActivatedAt { get; set; }
    public int? ActivatedBy { get; set; }
    public DateTime? DeactivatedAt { get; set; }
    public int? DeactivatedBy { get; set; }
    public string? DeactivationReason { get; set; }
    public string? Observations { get; set; }
    public bool NotifyOnFailure { get; set; }
    public int NotifyAfterFailures { get; set; }
    public string? NotificationEmails { get; set; }
    public DateTime? LastNotifiedAt { get; set; }
    public DateTime? LastRunAt { get; set; }
    public string? LastRunStatus { get; set; }
    public int? LastRunDurationMs { get; set; }
    public string? LastRunError { get; set; }
    public string? LastRunSource { get; set; }
    public DateTime? LastSuccessAt { get; set; }
    public int ConsecutiveFailures { get; set; }
    public DateTime CreatedAt { get; set; }
    public DateTime? UpdatedAt { get; set; }
}

/// <summary>Resultado de registrar una ejecución: lo necesario para decidir si se envía aviso por correo.</summary>
public sealed class ScheduledJobRunOutcome
{
    public string Name { get; set; } = "";
    public int PreviousFailures { get; set; }
    public int ConsecutiveFailures { get; set; }
    public bool NotifyOnFailure { get; set; }
    public int NotifyAfterFailures { get; set; }
    public string? NotificationEmails { get; set; }
    public DateTime? LastNotifiedAt { get; set; }
}

/// <summary>Tarea que existe en el código pero todavía no está configurada en la tabla (disponible para dar de alta).</summary>
public sealed class ScheduledJobDefinitionDto
{
    public string Key { get; set; } = "";
    public string Name { get; set; } = "";
    public string Category { get; set; } = "";
    public string Description { get; set; } = "";
    /// <summary>Horario sugerido por el desarrollador (nulo = solo manual).</summary>
    public string? DefaultCron { get; set; }
    public bool IsCritical { get; set; }
    public string? ModeParameter { get; set; }
    public string? ManualBlockedReason { get; set; }
    public int MinIntervalSeconds { get; set; } = 60;
}

/// <summary>Alta de una tarea disponible en el código: nombre y horario editables, nace inactiva salvo que se indique lo contrario.</summary>
public sealed class ScheduledJobCreateDto
{
    public string Key { get; set; } = "";
    public string? Name { get; set; }
    public string? CronExpression { get; set; }
    public bool IsEnabled { get; set; }
    public string? Observations { get; set; }
}
