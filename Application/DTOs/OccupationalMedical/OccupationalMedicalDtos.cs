namespace WsUtaSystem.Application.DTOs.OccupationalMedical;

/// <summary>Una solicitud del sistema del médico ocupacional (HR.syn_ExtMedicalRequests) con el empleado, jefe y médico ya resueltos por cédula.</summary>
public sealed class ExternalMedicalRequestDto
{
    public int ExternalRequestId { get; set; }
    /// <summary>Cédula tal como viene del origen. Solo se usa para resolver al empleado; no se guarda ni se devuelve por la API.</summary>
    public string? IdCard { get; set; }
    public DateTime? SubmittedAt { get; set; }
    public DateTime? ValidatedAt { get; set; }
    public DateTime? StartAt { get; set; }
    public DateTime? EndAt { get; set; }
    /// <summary>Estado: 1 procede, 0 no procede, NULL pendiente (decisión del médico).</summary>
    public bool? MedicalApproved { get; set; }
    /// <summary>EstadoJefe: 1 aprobó, 0 rechazó, NULL sin respuesta.</summary>
    public bool? BossApproved { get; set; }
    public DateTime? BossApprovedAt { get; set; }
    /// <summary>Empleados ACTIVOS de HR con esa cédula (0 = no está; más de 1 = ambiguo).</summary>
    public int EmployeeCandidateCount { get; set; }
    public int? EmployeeId { get; set; }
    /// <summary>Jefe que aprobó, solo si existe como empleado activo de HR (NULL = no identificado; no se inventa).</summary>
    public int? BossEmployeeId { get; set; }
    /// <summary>Usuario médico que validó, solo si existe como empleado activo de HR.</summary>
    public int? MedicalEmployeeId { get; set; }
}

/// <summary>Vínculo solicitud externa → permiso de HR, con el estado actual del permiso para detectar cambios.</summary>
public sealed class OccMedLinkDto
{
    public long LinkId { get; set; }
    public int ExternalRequestId { get; set; }
    public int PermissionId { get; set; }
    public int EmployeeId { get; set; }
    public bool LastSourceApproved { get; set; }
    public string PermissionStatus { get; set; } = "";
    public DateTime StartDate { get; set; }
    public DateTime EndDate { get; set; }
    public decimal? HourTaken { get; set; }
    public string? Justification { get; set; }
}

/// <summary>Datos para crear o actualizar el permiso vinculado y su vínculo.</summary>
public sealed class OccMedPermissionData
{
    public int ExternalRequestId { get; set; }
    public int EmployeeId { get; set; }
    public int PermissionTypeId { get; set; }
    public DateTime StartDate { get; set; }
    public DateTime EndDate { get; set; }
    public decimal HourTaken { get; set; }
    /// <summary>Aprobador final en HR (médico si es empleado; si no, el jefe; si ninguno, NULL).</summary>
    public int? ApprovedBy { get; set; }
    public DateTime? ApprovedAt { get; set; }
    public string Justification { get; set; } = "";
    public string Status { get; set; } = "Approved";
    public int? BossEmployeeId { get; set; }
    public DateTime? BossApprovedAt { get; set; }
    public int? MedicalEmployeeId { get; set; }
    public DateTime? MedicalApprovedAt { get; set; }
    public bool SourceApproved { get; set; } = true;
}

/// <summary>Decisión tomada (o que se tomaría en modo sombra) para una solicitud.</summary>
public sealed class OccMedSyncItemDto
{
    public int ExternalRequestId { get; set; }
    public int? EmployeeId { get; set; }
    /// <summary>CREATE | UPDATE | REVOKE | REAPPROVE | UNCHANGED | LISTED_ONLY | REVIEW</summary>
    public string Decision { get; set; } = "";
    /// <summary>Motivo cuando no se crea (PENDING_BOSS, BOSS_REJECTED, MEDICAL_REJECTED, PENDING_MEDICAL, NO_DATES, TOO_LONG, ...).</summary>
    public string? Reason { get; set; }
    public DateTime? StartDate { get; set; }
    public DateTime? EndDate { get; set; }
    public int? PermissionId { get; set; }
    /// <summary>Días ya vencidos de la ventana en los que hoy figura ausencia y que este permiso cubriría.</summary>
    public int? AbsenceDaysCovered { get; set; }
    public int? AbsenceMinutesCovered { get; set; }
}

/// <summary>Rango y modo elegidos a mano para una pasada manual de la sincronización del médico ocupacional.</summary>
public sealed class OccMedRunRequestDto
{
    /// <summary>Solo solicitudes cuyo período termina en o después de esta fecha (yyyy-MM-dd). Vacía = sin límite inferior.</summary>
    public DateOnly? FromDate { get; set; }
    /// <summary>Solo solicitudes cuyo período empieza en o antes de esta fecha. Vacía = sin límite superior.</summary>
    public DateOnly? ToDate { get; set; }
    /// <summary>true = solo simula aunque el modo esté en ON.</summary>
    public bool SimulateOnly { get; set; }
    /// <summary>Lo fija el servidor: ejecución manual, donde la elección Simular/Ejecutar no depende del modo guardado (que gobierna solo lo automático).</summary>
    [System.Text.Json.Serialization.JsonIgnore]
    public bool Manual { get; set; }
}

public sealed class OccMedSyncResultDto
{
    public DateTime? FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    /// <summary>Permisos creados, actualizados, reaprobados o retirados realmente (0 en modo sombra).</summary>
    public int RecordsAffected => Mode == "ON" ? Created + Updated + Reapproved + Revoked - Failed : 0;

    /// <summary>Resumen legible con el número de registros creados/afectados (o que se crearían en modo sombra).</summary>
    public string Text =>
        $"Rango {(FromDate.HasValue ? FromDate.Value.ToString("yyyy-MM-dd") : "sin límite")}..{(ToDate.HasValue ? ToDate.Value.ToString("yyyy-MM-dd") : "sin límite")}. Modo {Mode}" +
        (Aborted ? $" ABORTADA: {AbortReason}" : $": origen {SourceRows} solicitudes; {(Mode == "ON" ? "permisos creados" : "se crearían")} {Created}; {(Mode == "ON" ? "actualizados" : "se actualizarían")} {Updated}; " +
            $"reaprobados {Reapproved}; retirados {Revoked}; sin cambio {Unchanged}; en revisión {Review}; fallidos {Failed}. Registros afectados: {RecordsAffected}");

    /// <summary>ON = escribe; OFF = modo sombra (solo informa lo que haría).</summary>
    public string Mode { get; set; } = "OFF";
    public bool Aborted { get; set; }
    public string? AbortReason { get; set; }
    public int SourceRows { get; set; }
    public int FullyApproved { get; set; }
    public int Created { get; set; }
    public int Updated { get; set; }
    public int Revoked { get; set; }
    public int Reapproved { get; set; }
    public int Unchanged { get; set; }
    public int ListedOnly { get; set; }
    public int Review { get; set; }
    public int Failed { get; set; }
    public Dictionary<string, int> ReasonCounts { get; set; } = new();
    public List<OccMedSyncItemDto> Items { get; set; } = new();

    public override string ToString() =>
        $"Modo={Mode} Abortada={Aborted} Origen={SourceRows} TotalmenteAprobadas={FullyApproved} Crear={Created} Actualizar={Updated} Retirar={Revoked} Reaprobar={Reapproved} SinCambio={Unchanged} SoloLista={ListedOnly} Revisión={Review} Fallidas={Failed}";
}

/// <summary>Solicitud del médico ocupacional aún no aprobada por completo: se muestra solo para consulta (sin cédula ni datos clínicos).</summary>
public sealed class OccMedListedRequestDto
{
    /// <summary>Sistema de origen del registro (siempre el del médico ocupacional): permite a la pantalla indicar de dónde proviene.</summary>
    public string Source { get; set; } = "OCC_MED";
    public int ExternalRequestId { get; set; }
    public int? EmployeeId { get; set; }
    public DateTime? StartDate { get; set; }
    public DateTime? EndDate { get; set; }
    public DateTime? SubmittedAt { get; set; }
    /// <summary>PENDING_BOSS | BOSS_REJECTED | PENDING_MEDICAL | MEDICAL_REJECTED.</summary>
    public string Reason { get; set; } = "";
}

/// <summary>Página de solicitudes en trámite.</summary>
public sealed class OccMedListedPageDto
{
    public int Total { get; set; }
    public int Page { get; set; }
    public int PageSize { get; set; }
    public IReadOnlyList<OccMedListedRequestDto> Items { get; set; } = Array.Empty<OccMedListedRequestDto>();
}
