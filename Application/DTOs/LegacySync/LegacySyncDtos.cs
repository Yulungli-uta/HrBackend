namespace WsUtaSystem.Application.DTOs.LegacySync;

/// <summary>Rango y modo elegidos a mano para una pasada manual de sincronización con el legado.</summary>
public sealed class LegacySyncRunRequestDto
{
    /// <summary>Fecha inicial (yyyy-MM-dd). Vacía = la ventana configurada (LEGACY_*_WINDOW_DAYS).</summary>
    public DateOnly? FromDate { get; set; }
    /// <summary>Fecha final (yyyy-MM-dd). Vacía = hasta lo último que tenga el legado.</summary>
    public DateOnly? ToDate { get; set; }
    /// <summary>true = solo simula aunque el modo esté en ON.</summary>
    public bool SimulateOnly { get; set; }
    /// <summary>
    /// Lo fija el servidor (nunca el cliente): ejecución manual desde la pantalla. En manual la elección Simular/Ejecutar la hace quien
    /// pulsa el botón y no depende del modo guardado, que solo gobierna las ejecuciones automáticas.
    /// </summary>
    [System.Text.Json.Serialization.JsonIgnore]
    public bool Manual { get; set; }
}

/// <summary>Resumen que devuelve HR.sp_SyncLegacyPunches (una fila).</summary>
public sealed class LegacyPunchSyncRowDto
{
    /// <summary>APPLIED | SHADOW | LOCKED | NO_SOURCE.</summary>
    public string Status { get; set; } = "";
    public int SourceEvents { get; set; }
    public int ToInsert { get; set; }
    public int Inserted { get; set; }
    public int AlreadyExist { get; set; }
    public int NearDuplicates { get; set; }
    public int ExcludedWebRule { get; set; }
    public int Unmapped { get; set; }
    public int InactiveEvents { get; set; }
    public DateTime? BatchMark { get; set; }
}

/// <summary>Fechas de picadas nuevas por empleado (para reprocesar la asistencia de esos días).</summary>
public sealed class LegacyPunchAffectedDto
{
    public int EmployeeId { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
}

/// <summary>Resumen que devuelve HR.sp_SyncLegacyLeaves (una fila).</summary>
public sealed class LegacyLeaveSyncRowDto
{
    public string Status { get; set; } = "";
    public int SourceRows { get; set; }
    public int NewFullDays { get; set; }
    public int PermissionBlocks { get; set; }
    public int VacationBlocks { get; set; }
    public int HourlyNew { get; set; }
    public int InsertedPermissions { get; set; }
    public int InsertedVacations { get; set; }
    public int Unmapped { get; set; }
    public DateTime? BatchMark { get; set; }
}

/// <summary>Resultado de una pasada de sincronización de picadas.</summary>
public sealed class LegacyPunchSyncResultDto
{
    /// <summary>ON = insertó; OFF = solo simuló.</summary>
    public string Mode { get; set; } = "OFF";
    public LegacyPunchSyncRowDto Summary { get; set; } = new();
    public DateTime FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    public int ReprocessedEmployees { get; set; }
    public int ReprocessSkipped { get; set; }
    public int ReprocessFailed { get; set; }

    public override string ToString() =>
        $"Rango {FromDate:yyyy-MM-dd}..{(ToDate.HasValue ? ToDate.Value.ToString("yyyy-MM-dd") : "sin límite")}. Modo {Mode} ({Summary.Status}): origen {Summary.SourceEvents} eventos; {(Mode == "ON" ? "registros creados" : "registros que se crearían")} {Summary.Inserted}; ya existían {Summary.AlreadyExist}; " +
        $"casi duplicadas omitidas {Summary.NearDuplicates}; excluidas por regla web {Summary.ExcludedWebRule}; sin empleado {Summary.Unmapped}; reprocesados {ReprocessedEmployees} (omitidos {ReprocessSkipped}, fallidos {ReprocessFailed})";
}

/// <summary>Resultado de una pasada de sincronización de permisos y vacaciones.</summary>
public sealed class LegacyLeaveSyncResultDto
{
    public string Mode { get; set; } = "OFF";
    public LegacyLeaveSyncRowDto Summary { get; set; } = new();
    public DateTime FromDate { get; set; }
    public DateTime? ToDate { get; set; }

    public override string ToString() =>
        $"Rango {FromDate:yyyy-MM-dd}..{(ToDate.HasValue ? ToDate.Value.ToString("yyyy-MM-dd") : "sin límite")}. Modo {Mode} ({Summary.Status}): origen {Summary.SourceRows} filas; días completos nuevos {Summary.NewFullDays}; " +
        $"{(Mode == "ON" ? "registros creados" : "registros que se crearían")}: {Summary.InsertedPermissions} permisos y {Summary.InsertedVacations} vacaciones (total {Summary.InsertedPermissions + Summary.InsertedVacations}); sin empleado {Summary.Unmapped}";
}
