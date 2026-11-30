namespace WsUtaSystem.Application.DTOs.AttendanceReprocess;

/// <summary>Permiso (P) o vacación (V) cuyo efecto en la asistencia está pendiente de procesar (HR.vw_AttendancePendingLeaves).</summary>
public sealed class PendingAttendanceLeaveDto
{
    /// <summary>"P" = permiso, "V" = vacación.</summary>
    public string SourceType { get; set; } = "";
    public int SourceId { get; set; }
    public int EmployeeId { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    /// <summary>Huella actual de los campos que afectan la asistencia.</summary>
    public string Fingerprint { get; set; } = "";
    /// <summary>NEVER_PROCESSED o CHANGED.</summary>
    public string PendingReason { get; set; } = "";
    /// <summary>Primer día ya vencido (anterior a hoy) que debe reprocesarse.</summary>
    public DateTime PastFromDate { get; set; }
    /// <summary>Último día ya vencido (hasta ayer) que debe reprocesarse.</summary>
    public DateTime PastToDate { get; set; }
}

/// <summary>Plan masivo de vacaciones (M) o planificación de horas extra/recuperación (T) pendiente de procesar (HR.vw_AttendancePendingPlans).</summary>
public sealed class PendingAttendancePlanDto
{
    /// <summary>"M" = plan masivo de vacaciones, "T" = planificación de tiempo.</summary>
    public string SourceType { get; set; } = "";
    public int SourceId { get; set; }
    public string Fingerprint { get; set; } = "";
    public string PendingReason { get; set; } = "";
    public DateTime PastFromDate { get; set; }
    public DateTime PastToDate { get; set; }
}

/// <summary>Datos de la asistencia ya calculada de un empleado en un rango, para decidir si se reprocesa.</summary>
public sealed class AttendanceRangeInfoDto
{
    /// <summary>Filas calculadas del empleado dentro del rango.</summary>
    public int CalculationRows { get; set; }
    /// <summary>Días del rango con minutos de recuperación ya aplicados (reprocesarlos descuenta el saldo dos veces).</summary>
    public int RecoveryDays { get; set; }
    /// <summary>El empleado tiene alguna fila de asistencia alguna vez (si no, está fuera del universo de asistencia).</summary>
    public bool EmployeeHasAnyCalculation { get; set; }
}

/// <summary>Resultado de una corrida del reproceso de asistencia.</summary>
public sealed class AttendanceReprocessResultDto
{
    /// <summary>ON = reprocesa; OFF = solo informa los pendientes.</summary>
    public string Mode { get; set; } = "OFF";
    /// <summary>Pendientes al iniciar la corrida (con días ya vencidos).</summary>
    public int Pending { get; set; }
    public int Reprocessed { get; set; }
    /// <summary>Quedaron en revisión manual (más antiguos que el tope o con recuperación aplicada).</summary>
    public int Review { get; set; }
    /// <summary>Empleado fuera del universo de asistencia: nada que reprocesar.</summary>
    public int NotApplicable { get; set; }
    public int Failed { get; set; }
    /// <summary>Planes (masivos de vacaciones o de horas extra/recuperación) pendientes al iniciar la corrida.</summary>
    public int PendingPlans { get; set; }
    public int PlansReprocessed { get; set; }

    public override string ToString() =>
        $"Modo={Mode} Pendientes={Pending} Reprocesados={Reprocessed} Revisión={Review} NoAplica={NotApplicable} Fallidos={Failed} Planes={PendingPlans}/{PlansReprocessed}";
}

/// <summary>Resultado de la conciliación mensual de asistencia (solo informe).</summary>
public sealed class AttendanceReconciliationResultDto
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    /// <summary>Días con minutos de permiso sin ningún permiso aprobado que los respalde (sin contar los médicos).</summary>
    public int OrphanPermissionDays { get; set; }
    /// <summary>Días con minutos de vacación sin ninguna vacación vigente que los respalde.</summary>
    public int OrphanVacationDays { get; set; }
    /// <summary>Días laborables con vacación vigente pero sin minutos de vacación calculados.</summary>
    public int VacationWithoutEffectDays { get; set; }
    /// <summary>Días laborables con permiso aprobado de día completo pero sin minutos de permiso calculados.</summary>
    public int PermissionWithoutEffectDays { get; set; }
    /// <summary>Permisos/vacaciones/planes pendientes de reprocesar al momento de la conciliación.</summary>
    public int PendingLeaves { get; set; }
    public int PendingPlans { get; set; }
    public int Total => OrphanPermissionDays + OrphanVacationDays + VacationWithoutEffectDays + PermissionWithoutEffectDays;

    public override string ToString() =>
        $"{From:yyyy-MM-dd}..{To:yyyy-MM-dd} PermisoHuérfano={OrphanPermissionDays} VacaciónHuérfana={OrphanVacationDays} VacaciónSinEfecto={VacationWithoutEffectDays} PermisoSinEfecto={PermissionWithoutEffectDays} Pendientes={PendingLeaves}/{PendingPlans}";
}
