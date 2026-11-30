/* Definiciones ORIGINALES (antes del script 75) de HR.vw_LeaveWindows, HR.sp_ProcessAttendanceLeavesDay y HR.sp_ProcessTimePlanningForEmployeeDay. Para revertir: ejecutar este archivo con sqlcmd -I (cada bloque usa CREATE OR ALTER). */
GO
CREATE OR ALTER   PROCEDURE HR.sp_ProcessAttendanceLeavesDay
(
    @EmployeeID INT,
    @WorkDate   DATE,
    @JourneyNumber INT = 1
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    /**********************************************************************
      PROCEDIMIENTO: HR.sp_ProcessAttendanceLeavesDay
      DESCRIPCIÓN:
          Aplica permisos, vacaciones y licencias médicas al consolidado
          diario de asistencia del empleado.

      RESPONSABILIDADES:
          - Calcular minutos cubiertos por vacaciones
          - Calcular minutos cubiertos por permisos
          - Identificar permisos médicos
          - Identificar minutos que descuentan vacaciones
          - Actualizar flags relacionados
    **********************************************************************/

    DECLARE
        @EntryTime TIME,
        @ExitTime TIME,
        @HasLunch BIT,
        @LunchStartT TIME,
        @LunchEndT TIME,
        @RequiredMinutes INT,
        @AbsentMinutes INT,
        @DayStart DATETIME2,
        @DayEnd DATETIME2,
        @ShiftStart DATETIME2,
        @ShiftEnd DATETIME2,
        @LunchStart DATETIME2 = NULL,
        @LunchEnd DATETIME2 = NULL;

    SELECT
        @EntryTime = ScheduledEntryTime,
        @ExitTime = ScheduledExitTime,
        @HasLunch = ScheduledHasLunchBreak,
        @LunchStartT = ScheduledLunchStart,
        @LunchEndT = ScheduledLunchEnd,
        @RequiredMinutes = ScheduledMinutes,
        @AbsentMinutes = AbsentMinutes
    FROM HR.tbl_AttendanceCalculations
    WHERE EmployeeID = @EmployeeID
      AND WorkDate = @WorkDate
      AND JourneyNumber = @JourneyNumber;

    IF @EntryTime IS NULL OR @ExitTime IS NULL
        RETURN;

    SET @AbsentMinutes = ISNULL(@AbsentMinutes, 0);

    SET @DayStart = CAST(@WorkDate AS DATETIME2);
    SET @DayEnd   = DATEADD(DAY, 1, @DayStart);

    SET @ShiftStart = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @EntryTime), @DayStart);

    IF (@ExitTime <= @EntryTime)
        SET @ShiftEnd = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @ExitTime), DATEADD(DAY, 1, @DayStart));
    ELSE
        SET @ShiftEnd = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @ExitTime), @DayStart);

    IF (@HasLunch = 1 AND @LunchStartT IS NOT NULL AND @LunchEndT IS NOT NULL)
    BEGIN
        SET @LunchStart = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @LunchStartT), @DayStart);
        SET @LunchEnd   = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @LunchEndT), @DayStart);

        IF (@LunchEndT <= @LunchStartT)
            SET @LunchEnd = DATEADD(DAY, 1, @LunchEnd);
    END;

    DECLARE
        @VacationMinutes INT = 0,
        @PermissionMinutes INT = 0,
        @MedicalLeaveMinutes INT = 0,
        @VacationDeductedMinutes INT = 0,
        @PaidLeaveMinutes INT = 0,
        @UnpaidLeaveMinutes INT = 0,
        @HasVacation BIT = 0,
        @HasPermission BIT = 0,
        @HasMedicalLeave BIT = 0;

    DECLARE @EmployeeDepartmentId INT;
    SELECT @EmployeeDepartmentId = DepartmentId FROM HR.tbl_Employees WHERE EmployeeID = @EmployeeID;

    ;WITH VacationWindows AS
    (
        SELECT
            OverlapStart = CASE WHEN CAST(v.StartDate AS DATETIME2) > @ShiftStart THEN CAST(v.StartDate AS DATETIME2) ELSE @ShiftStart END,
            OverlapEnd   = CASE WHEN DATEADD(DAY, 1, CAST(v.EndDate AS DATETIME2)) < @ShiftEnd THEN DATEADD(DAY, 1, CAST(v.EndDate AS DATETIME2)) ELSE @ShiftEnd END
        FROM HR.tbl_Vacations v
        WHERE v.EmployeeID = @EmployeeID
          AND v.Status IN ('Planned', 'Approved', 'InProgress', 'Completed')
          AND @WorkDate BETWEEN v.StartDate AND v.EndDate

        UNION ALL

        -- Planificación masiva de vacaciones (cierre institucional/departamental) En
        -- Ejecución o ya Finalizada, salvo que el empleado esté en la exclusión de ese
        -- plan (2026-08-17; estados actualizados 2026-08-18 tras pasar la transición de
        -- estado a automática por fecha vía DailyMassVacationPlanTransitionJob).
        -- No crea filas en tbl_Vacations, se lee directo de acá — aditivo, no afecta a
        -- nadie fuera de un plan que le aplique.
        -- Modo "por horas" (StartTime/EndTime con valor, StartDate=EndDate): la ventana es
        -- solo esa franja del día, no el día completo.
        -- 2026-08-18: Status se resuelve por HR.ref_Types (categoría
        -- MASS_VACATION_PLAN_STATUS, valores IN_PROGRESS/FINISHED), no por string
        -- hardcodeado — el TypeID es IDENTITY y varía entre ambientes.
        SELECT
            OverlapStart = CASE
                WHEN mvp.StartTime IS NOT NULL AND mvp.EndTime IS NOT NULL
                    THEN CASE WHEN DATEADD(MINUTE, DATEDIFF(MINUTE, 0, mvp.StartTime), CAST(mvp.StartDate AS DATETIME2)) > @ShiftStart
                              THEN DATEADD(MINUTE, DATEDIFF(MINUTE, 0, mvp.StartTime), CAST(mvp.StartDate AS DATETIME2))
                              ELSE @ShiftStart END
                ELSE CASE WHEN CAST(mvp.StartDate AS DATETIME2) > @ShiftStart THEN CAST(mvp.StartDate AS DATETIME2) ELSE @ShiftStart END
            END,
            OverlapEnd = CASE
                WHEN mvp.StartTime IS NOT NULL AND mvp.EndTime IS NOT NULL
                    THEN CASE WHEN DATEADD(MINUTE, DATEDIFF(MINUTE, 0, mvp.EndTime), CAST(mvp.StartDate AS DATETIME2)) < @ShiftEnd
                              THEN DATEADD(MINUTE, DATEDIFF(MINUTE, 0, mvp.EndTime), CAST(mvp.StartDate AS DATETIME2))
                              ELSE @ShiftEnd END
                ELSE CASE WHEN DATEADD(DAY, 1, CAST(mvp.EndDate AS DATETIME2)) < @ShiftEnd THEN DATEADD(DAY, 1, CAST(mvp.EndDate AS DATETIME2)) ELSE @ShiftEnd END
            END
        FROM HR.tbl_MassVacationPlan mvp
        WHERE mvp.StatusTypeId IN (
              SELECT rt.TypeID FROM HR.ref_Types rt
              WHERE rt.Category = 'MASS_VACATION_PLAN_STATUS' AND rt.Name IN ('IN_PROGRESS', 'FINISHED')
          )
          AND mvp.IsDeleted = 0
          AND (mvp.DepartmentId IS NULL OR mvp.DepartmentId = @EmployeeDepartmentId)
          AND @WorkDate BETWEEN mvp.StartDate AND mvp.EndDate
          AND NOT EXISTS (
              SELECT 1 FROM HR.tbl_MassVacationPlanExclusion mvpe
              WHERE mvpe.PlanId = mvp.PlanId AND mvpe.EmployeeId = @EmployeeID
          )
    )
    SELECT
        @VacationMinutes = ISNULL(SUM(
            CASE
                WHEN OverlapEnd <= OverlapStart THEN 0
                ELSE DATEDIFF(MINUTE, OverlapStart, OverlapEnd)
                     - CASE
                           WHEN @HasLunch = 1
                                AND @LunchStart IS NOT NULL
                                AND @LunchEnd IS NOT NULL
                                AND OverlapStart < @LunchEnd
                                AND OverlapEnd > @LunchStart
                               THEN DATEDIFF(MINUTE,
                                     CASE WHEN OverlapStart > @LunchStart THEN OverlapStart ELSE @LunchStart END,
                                     CASE WHEN OverlapEnd   < @LunchEnd   THEN OverlapEnd   ELSE @LunchEnd END)
                           ELSE 0
                       END
            END
        ), 0)
    FROM VacationWindows;

    /* 2026-11-05: permiso de día completo (o de varios días) guardado solo con fechas.
       El formulario guarda Inicio y Fin a las 00:00 (sin hora); con el Fin crudo la ventana medía 0 minutos
       y el permiso no justificaba la ausencia. Igual que las vacaciones, el Fin de un permiso sin hora es
       INCLUSIVO: la ventana llega hasta el final de ese día.
       Solo aplica si Inicio y Fin vienen exactamente a las 00:00 y HourTaken es nulo, 0 o una jornada completa
       o más. Un HourTaken entre 1 y (jornada - 1) con fechas sin hora es un permiso por horas guardado sin
       horario: ese no se interpreta como día completo (se conserva el comportamiento anterior). */
    DECLARE @WorkMinPerDay INT =
        ISNULL((SELECT TOP 1 TRY_CAST(Pvalues AS INT) FROM HR.tbl_Parameters WHERE Name = 'WORK_MINUTES_PER_DAY' AND IsActive = 1), 480);
    IF @WorkMinPerDay IS NULL OR @WorkMinPerDay <= 0 SET @WorkMinPerDay = 480;

    ;WITH PermissionWindows AS
    (
        SELECT
            pt.IsMedical,
            p.ChargedToVacation,
            OverlapStart = CASE WHEN p.StartDate > @ShiftStart THEN p.StartDate ELSE @ShiftStart END,
            OverlapEnd   = CASE WHEN x.EffEnd    < @ShiftEnd   THEN x.EffEnd    ELSE @ShiftEnd   END
        FROM HR.tbl_Permissions p
        INNER JOIN HR.tbl_PermissionTypes pt
            ON pt.TypeID = p.PermissionTypeID
        CROSS APPLY (SELECT EffEnd = CASE WHEN CAST(p.StartDate AS TIME) = '00:00:00'
                                           AND CAST(p.EndDate   AS TIME) = '00:00:00'
                                           AND (p.HourTaken IS NULL OR p.HourTaken = 0 OR p.HourTaken >= @WorkMinPerDay)
                                          THEN DATEADD(DAY, 1, p.EndDate) ELSE p.EndDate END) x
        WHERE p.EmployeeID = @EmployeeID
          AND p.Status = 'Approved'
          AND p.StartDate < @ShiftEnd
          AND x.EffEnd    > @ShiftStart
    )
    SELECT
        @PermissionMinutes = ISNULL(SUM(
            CASE
                WHEN OverlapEnd <= OverlapStart THEN 0
                ELSE DATEDIFF(MINUTE, OverlapStart, OverlapEnd)
                     - CASE
                           WHEN @HasLunch = 1
                                AND @LunchStart IS NOT NULL
                                AND @LunchEnd IS NOT NULL
                                AND OverlapStart < @LunchEnd
                                AND OverlapEnd > @LunchStart
                               THEN DATEDIFF(MINUTE,
                                     CASE WHEN OverlapStart > @LunchStart THEN OverlapStart ELSE @LunchStart END,
                                     CASE WHEN OverlapEnd   < @LunchEnd   THEN OverlapEnd   ELSE @LunchEnd END)
                           ELSE 0
                       END
            END
        ), 0),
        @MedicalLeaveMinutes = ISNULL(SUM(
            CASE
                WHEN IsMedical = 1 AND OverlapEnd > OverlapStart
                    THEN DATEDIFF(MINUTE, OverlapStart, OverlapEnd)
                         - CASE
                               WHEN @HasLunch = 1
                                    AND @LunchStart IS NOT NULL
                                    AND @LunchEnd IS NOT NULL
                                    AND OverlapStart < @LunchEnd
                                    AND OverlapEnd > @LunchStart
                                   THEN DATEDIFF(MINUTE,
                                         CASE WHEN OverlapStart > @LunchStart THEN OverlapStart ELSE @LunchStart END,
                                         CASE WHEN OverlapEnd   < @LunchEnd   THEN OverlapEnd   ELSE @LunchEnd END)
                               ELSE 0
                           END
                ELSE 0
            END
        ), 0),
        @VacationDeductedMinutes = ISNULL(SUM(
            CASE
                WHEN ChargedToVacation = 1 AND OverlapEnd > OverlapStart
                    THEN DATEDIFF(MINUTE, OverlapStart, OverlapEnd)
                         - CASE
                               WHEN @HasLunch = 1
                                    AND @LunchStart IS NOT NULL
                                    AND @LunchEnd IS NOT NULL
                                    AND OverlapStart < @LunchEnd
                                    AND OverlapEnd > @LunchStart
                                   THEN DATEDIFF(MINUTE,
                                         CASE WHEN OverlapStart > @LunchStart THEN OverlapStart ELSE @LunchStart END,
                                         CASE WHEN OverlapEnd   < @LunchEnd   THEN OverlapEnd   ELSE @LunchEnd END)
                               ELSE 0
                           END
                ELSE 0
            END
        ), 0)
    FROM PermissionWindows;

    /* Permiso por horas que cubre el atraso o la salida anticipada (2026-10-16).
       Antes solo se descontaba de la ausencia: un permiso que empezaba en la hora de ingreso
       (o terminaba en la de salida) dejaba igual el atraso / la salida anticipada que Base
       calculó contra la picada real. Se mide la parte del permiso que cae entre el inicio del
       turno y la primera picada (atraso) o entre la última picada y el fin del turno (salida),
       sin contar el almuerzo, y se descuenta de MinutesLate / TardinessMin / EarlyLeaveMinutes.
       Solo corre después de Base en el mismo pipeline, que reinicia esos valores en cada corrida. */
    DECLARE
        @FirstPunchIn DATETIME2, @LastPunchOut DATETIME2,
        @CurMinutesLate INT = 0, @CurTardiness INT = 0, @CurEarlyLeave INT = 0,
        @LateCovered INT = 0, @EarlyCovered INT = 0;

    SELECT
        @FirstPunchIn = FirstPunchIn,
        @LastPunchOut = LastPunchOut,
        @CurMinutesLate = ISNULL(MinutesLate, 0),
        @CurTardiness = ISNULL(TardinessMin, 0),
        @CurEarlyLeave = ISNULL(EarlyLeaveMinutes, 0)
    FROM HR.tbl_AttendanceCalculations
    WHERE EmployeeID = @EmployeeID
      AND WorkDate = @WorkDate
      AND JourneyNumber = @JourneyNumber;

    IF (@CurMinutesLate > 0 AND @FirstPunchIn IS NOT NULL) OR (@CurEarlyLeave > 0 AND @LastPunchOut IS NOT NULL)
    BEGIN
        ;WITH Cover AS
        (
            SELECT
                LateStart  = CASE WHEN p.StartDate > @ShiftStart THEN p.StartDate ELSE @ShiftStart END,
                LateEnd    = CASE WHEN x.EffEnd < @FirstPunchIn THEN x.EffEnd ELSE @FirstPunchIn END,
                EarlyStart = CASE WHEN p.StartDate > @LastPunchOut THEN p.StartDate ELSE @LastPunchOut END,
                EarlyEnd   = CASE WHEN x.EffEnd < @ShiftEnd THEN x.EffEnd ELSE @ShiftEnd END
            FROM HR.tbl_Permissions p
            CROSS APPLY (SELECT EffEnd = CASE WHEN CAST(p.StartDate AS TIME) = '00:00:00'
                                               AND CAST(p.EndDate   AS TIME) = '00:00:00'
                                               AND (p.HourTaken IS NULL OR p.HourTaken = 0 OR p.HourTaken >= @WorkMinPerDay)
                                              THEN DATEADD(DAY, 1, p.EndDate) ELSE p.EndDate END) x
            WHERE p.EmployeeID = @EmployeeID
              AND p.Status = 'Approved'
              AND p.StartDate < @ShiftEnd
              AND x.EffEnd    > @ShiftStart
        )
        SELECT
            @LateCovered = ISNULL(SUM(CASE WHEN @FirstPunchIn IS NOT NULL AND LateEnd > LateStart
                THEN DATEDIFF(MINUTE, LateStart, LateEnd) - CASE WHEN @HasLunch = 1 AND @LunchStart IS NOT NULL AND @LunchEnd IS NOT NULL AND LateStart < @LunchEnd AND LateEnd > @LunchStart THEN DATEDIFF(MINUTE, CASE WHEN LateStart > @LunchStart THEN LateStart ELSE @LunchStart END, CASE WHEN LateEnd < @LunchEnd THEN LateEnd ELSE @LunchEnd END) ELSE 0 END ELSE 0 END), 0),
            @EarlyCovered = ISNULL(SUM(CASE WHEN @LastPunchOut IS NOT NULL AND EarlyEnd > EarlyStart
                THEN DATEDIFF(MINUTE, EarlyStart, EarlyEnd) - CASE WHEN @HasLunch = 1 AND @LunchStart IS NOT NULL AND @LunchEnd IS NOT NULL AND EarlyStart < @LunchEnd AND EarlyEnd > @LunchStart THEN DATEDIFF(MINUTE, CASE WHEN EarlyStart > @LunchStart THEN EarlyStart ELSE @LunchStart END, CASE WHEN EarlyEnd < @LunchEnd THEN EarlyEnd ELSE @LunchEnd END) ELSE 0 END ELSE 0 END), 0)
        FROM Cover;
    END;

    IF @LateCovered > @CurMinutesLate SET @LateCovered = @CurMinutesLate;
    IF @EarlyCovered > @CurEarlyLeave SET @EarlyCovered = @CurEarlyLeave;
    IF @LateCovered < 0 SET @LateCovered = 0;
    IF @EarlyCovered < 0 SET @EarlyCovered = 0;

    IF @VacationMinutes < 0 SET @VacationMinutes = 0;
    IF @PermissionMinutes < 0 SET @PermissionMinutes = 0;
    IF @MedicalLeaveMinutes < 0 SET @MedicalLeaveMinutes = 0;
    IF @VacationDeductedMinutes < 0 SET @VacationDeductedMinutes = 0;

    /* BUG ORIGINAL: VacationMinutes/PermissionMinutes/MedicalLeaveMinutes se
       calculaban pero nunca se restaban de AbsentMinutes, causando doble
       penalización (un día de vacación/permiso/licencia aprobada quedaba
       como ausencia completa Y descontaba el saldo correspondiente).
       Mismo patrón de clamp que ya usa sp_ProcessAttendanceJustificationsDay
       para las justificaciones de marcación. */
    SET @AbsentMinutes = CASE
                              WHEN (@VacationMinutes + @PermissionMinutes + @MedicalLeaveMinutes) >= @AbsentMinutes
                                  THEN 0
                              ELSE @AbsentMinutes - (@VacationMinutes + @PermissionMinutes + @MedicalLeaveMinutes)
                          END;

    SET @HasVacation = CASE WHEN @VacationMinutes > 0 THEN 1 ELSE 0 END;
    SET @HasPermission = CASE WHEN @PermissionMinutes > 0 THEN 1 ELSE 0 END;
    SET @HasMedicalLeave = CASE WHEN @MedicalLeaveMinutes > 0 THEN 1 ELSE 0 END;

    -- Regla provisional:
    -- PaidLeaveMinutes = permisos que no descuentan vacaciones
    -- UnpaidLeaveMinutes = 0 (hasta que exista una regla explícita de permisos no remunerados)
    SET @PaidLeaveMinutes = CASE
                                WHEN @PermissionMinutes - @VacationDeductedMinutes > 0
                                    THEN @PermissionMinutes - @VacationDeductedMinutes
                                ELSE 0
                            END;

    SET @UnpaidLeaveMinutes = 0;

    UPDATE HR.tbl_AttendanceCalculations
    SET
        VacationMinutes = @VacationMinutes,
        PermissionMinutes = @PermissionMinutes,
        MedicalLeaveMinutes = @MedicalLeaveMinutes,
        VacationDeductedMinutes = @VacationDeductedMinutes,
        PaidLeaveMinutes = @PaidLeaveMinutes,
        UnpaidLeaveMinutes = @UnpaidLeaveMinutes,
        HasVacation = @HasVacation,
        HasPermission = @HasPermission,
        HasMedicalLeave = @HasMedicalLeave,
        AbsentMinutes = @AbsentMinutes,
        MinutesLate = @CurMinutesLate - @LateCovered,
        TardinessMin = CASE WHEN @CurTardiness - @LateCovered < 0 THEN 0 ELSE @CurTardiness - @LateCovered END,
        EarlyLeaveMinutes = @CurEarlyLeave - @EarlyCovered,
        UpdatedAt = GETDATE()
    WHERE EmployeeID = @EmployeeID
      AND WorkDate = @WorkDate
      AND JourneyNumber = @JourneyNumber;
END;




GO
CREATE OR ALTER PROCEDURE HR.sp_ProcessTimePlanningForEmployeeDay
(
    @EmployeeID        INT,
    @WorkDate          DATE,
    @Debug             BIT = 0,
    -- Fase 4 punto 4.5: horario ya resuelto (guardias, vía tbl_GuardShiftPlanning,
    -- que no usan tbl_EmployeeSchedules). Si vienen poblados, se usan directo y
    -- se omite la resolución interna por EmpSched más abajo.
    @OverrideEntryTime TIME = NULL,
    @OverrideExitTime  TIME = NULL,
    @JourneyNumber     INT = 1
)
AS
BEGIN
    SET NOCOUNT ON;

    --------------------------------------------------------------------
    -- 0) LOG INICIAL
    --------------------------------------------------------------------
    IF @Debug = 1 
        PRINT '============================================================';

    IF @Debug = 1 
        PRINT 'sp_ProcessTimePlanningForEmployeeDay INICIO - EmpID=' 
              + CAST(@EmployeeID AS VARCHAR(10)) 
              + ' Fecha=' + CONVERT(VARCHAR(10), @WorkDate, 120);

    --------------------------------------------------------------------
    -- 1) Verificar que exista cálculo de asistencia para ese día
    --------------------------------------------------------------------
    IF NOT EXISTS (
        SELECT 1
        FROM HR.tbl_AttendanceCalculations ac
        WHERE ac.EmployeeID = @EmployeeID
          AND ac.WorkDate   = @WorkDate
          AND ac.JourneyNumber = @JourneyNumber
    )
    BEGIN
        IF @Debug = 1
            PRINT 'No existe registro en HR.tbl_AttendanceCalculations para este empleado y fecha. Se aborta.';
        RETURN;
    END;

    --------------------------------------------------------------------
    -- 2) Obtener horario normal (Schedule) vigente para ese día
    --------------------------------------------------------------------
    DECLARE @EntryTime TIME = NULL,
            @ExitTime  TIME = NULL;

    IF @OverrideEntryTime IS NOT NULL AND @OverrideExitTime IS NOT NULL
    BEGIN
        -- Horario ya resuelto por el llamador (ej. guardias vía tbl_GuardShiftPlanning).
        SET @EntryTime = @OverrideEntryTime;
        SET @ExitTime  = @OverrideExitTime;
    END
    ELSE
    BEGIN
        ;WITH EmpSched AS (
            SELECT
                es.EmployeeID,
                es.ScheduleID,
                s.EntryTime,
                s.ExitTime,
                ROW_NUMBER() OVER (ORDER BY es.ValidFrom DESC) AS rn
            FROM HR.tbl_EmployeeSchedules es
            JOIN HR.tbl_Schedules s
                 ON s.ScheduleID = es.ScheduleID
            WHERE es.EmployeeID = @EmployeeID
              AND es.ValidFrom <= @WorkDate
              AND (es.ValidTo IS NULL OR es.ValidTo >= @WorkDate)
        )
        SELECT
            @EntryTime = EntryTime,
            @ExitTime  = ExitTime
        FROM EmpSched
        WHERE rn = 1;
    END;

    IF @EntryTime IS NULL OR @ExitTime IS NULL
    BEGIN
        -- No se encontró un horario claro para este día
        IF @Debug = 1 
            PRINT 'No se encontró horario (Schedule) para el empleado en la fecha indicada. No se aplicará planificación.';

        -- MOD: Si no hay horario pero sí podría haber quedado HE/Recovery de antes, los ponemos en 0
        UPDATE HR.tbl_AttendanceCalculations
        SET OvertimeMinutes  = 0,
            RecoveryExecutedMinutes = 0
        WHERE EmployeeID = @EmployeeID
          AND WorkDate   = @WorkDate
          AND JourneyNumber = @JourneyNumber;

        RETURN;
    END;

    IF @Debug = 1
        PRINT 'Horario normal detectado: '
              + CONVERT(VARCHAR(8), @EntryTime, 108) 
              + ' - ' 
              + CONVERT(VARCHAR(8), @ExitTime, 108);

    --------------------------------------------------------------------
    -- 3) Obtener planificación vigente para ese empleado/día
    --    PlanType IN ('Overtime','Recovery') y estado permitido.
    --------------------------------------------------------------------
    IF OBJECT_ID('tempdb..#Plans') IS NOT NULL DROP TABLE #Plans;

    SELECT 
        p.PlanID,
        p.PlanType,              -- 'Overtime' o 'Recovery'
        p.StartDate,
        p.EndDate,
        p.StartTime,
        p.EndTime,
        p.OvertimeType,
        p.Factor,
        pe.PlanEmployeeID
    INTO #Plans
    FROM HR.tbl_TimePlanning p
    JOIN HR.tbl_TimePlanningEmployees pe
         ON pe.PlanID     = p.PlanID
        AND pe.EmployeeID = @EmployeeID
    LEFT JOIN HR.ref_Types st
         ON st.TypeID   = p.PlanStatusTypeID
        AND st.Category = 'PLAN_STATUS'
    WHERE @WorkDate BETWEEN p.StartDate AND p.EndDate
      AND p.PlanType IN ('Overtime','Recovery')
      -- 2026-07-06: corrección sobre el fix de Fase 4. Se había restringido a
      -- solo 'Aprobado', pero se confirmó que en el flujo real NINGÚN plan
      -- llega nunca a ese estado — los endpoints /submit, /approve, /reject de
      -- TimePlanningsController están comentados (no existen en la API), y el
      -- formulario de creación del frontend manda siempre 'Borrador' de forma
      -- hardcodeada. Restringir a solo 'Aprobado' dejaba CERO planes válidos,
      -- rompiendo el pago de horas extra por completo. Se acepta 'Borrador'
      -- (el único estado alcanzable hoy) pero se mantiene excluido el caso de
      -- estado nulo/no clasificado (fail-open real del bug original).
      AND st.Name IN ('Aprobado', 'Planificado', 'Borrador', 'En Progreso', 'Completado');

    IF NOT EXISTS(SELECT 1 FROM #Plans)
    BEGIN
        IF @Debug = 1 
            PRINT 'No hay planificación Overtime/Recovery aplicable para este empleado en la fecha.';

        -- MOD: Si NO hay planificación, NO se permiten HE/REC de cálculo. Se ponen en 0.
        UPDATE HR.tbl_AttendanceCalculations
        SET OvertimeMinutes  = 0,
            RecoveryExecutedMinutes = 0
        WHERE EmployeeID = @EmployeeID
          AND WorkDate   = @WorkDate
          AND JourneyNumber = @JourneyNumber;

        RETURN;
    END;

    IF @Debug = 1
    BEGIN
        DECLARE @CountPlans INT;
        SELECT @CountPlans = COUNT(*) FROM #Plans;
        PRINT 'Planes encontrados (sin filtrar por horario): ' + CAST(@CountPlans AS VARCHAR(12));
    END;

    --------------------------------------------------------------------
    -- 4) Filtrar planes que estén completamente fuera del horario normal
    --------------------------------------------------------------------
    IF OBJECT_ID('tempdb..#ValidPlans') IS NOT NULL DROP TABLE #ValidPlans;

    SELECT 
        p.*,
        CASE 
            WHEN p.EndTime   <= @EntryTime 
                 OR p.StartTime >= @ExitTime 
                 THEN 1 
            ELSE 0 
        END AS IsOutsideSchedule
    INTO #ValidPlans
    FROM #Plans p;

    DELETE FROM #ValidPlans WHERE IsOutsideSchedule = 0;

    IF NOT EXISTS (SELECT 1 FROM #ValidPlans)
    BEGIN
        IF @Debug = 1 
            PRINT 'Todos los planes se solapan con el horario normal. No se aplica ninguno.';

        -- MOD: No hay NINGÚN plan válido → HE/Recovery deben quedar en 0
        UPDATE HR.tbl_AttendanceCalculations
        SET OvertimeMinutes  = 0,
            RecoveryExecutedMinutes = 0
        WHERE EmployeeID = @EmployeeID
          AND WorkDate   = @WorkDate
          AND JourneyNumber = @JourneyNumber;

        RETURN;
    END;

    IF @Debug = 1
    BEGIN
        DECLARE @CountValidPlans INT;
        SELECT @CountValidPlans = COUNT(*) FROM #ValidPlans;
        PRINT 'Planes válidos (fuera de horario normal): ' 
              + CAST(@CountValidPlans AS VARCHAR(12));
    END;

    --------------------------------------------------------------------
    -- 5) Obtener ventana de trabajo real (picadas)
    --------------------------------------------------------------------
    DECLARE @FirstPunchIn DATETIME2,
            @LastPunchOut DATETIME2;

    SELECT 
        @FirstPunchIn = ac.FirstPunchIn,
        @LastPunchOut = ac.LastPunchOut
    FROM HR.tbl_AttendanceCalculations ac
    WHERE ac.EmployeeID = @EmployeeID
      AND ac.WorkDate   = @WorkDate
      AND ac.JourneyNumber = @JourneyNumber;

    IF @FirstPunchIn IS NULL OR @LastPunchOut IS NULL
    BEGIN
        IF @Debug = 1
            PRINT 'No hay FirstPunchIn o LastPunchOut para este día. No se consideran minutos ejecutados en planificación.';

        UPDATE HR.tbl_AttendanceCalculations
        SET OvertimeMinutes   = 0,
            RecoveryExecutedMinutes  = 0
        WHERE EmployeeID = @EmployeeID
          AND WorkDate   = @WorkDate
          AND JourneyNumber = @JourneyNumber;

        RETURN;
    END;

    IF @Debug = 1
        PRINT 'Ventana trabajada según picadas: '
              + CONVERT(VARCHAR(19), @FirstPunchIn, 120)
              + ' - '
              + CONVERT(VARCHAR(19), @LastPunchOut, 120);

    --------------------------------------------------------------------
    -- 6) Calcular minutos de solapamiento (ejecución real) por plan
    --------------------------------------------------------------------
    IF OBJECT_ID('tempdb..#ExecPlans') IS NOT NULL DROP TABLE #ExecPlans;

    ;WITH PlanWindows AS (
        SELECT
            vp.PlanID,
            vp.PlanEmployeeID,
            vp.PlanType,
            vp.OvertimeType,
            vp.Factor,
            PlanStartDT = DATEADD(MINUTE, 
                                  DATEDIFF(MINUTE, CAST('00:00:00' AS TIME), vp.StartTime),
                                  CAST(@WorkDate AS DATETIME2)),
            PlanEndDT   = DATEADD(MINUTE, 
                                  DATEDIFF(MINUTE, CAST('00:00:00' AS TIME), vp.EndTime),
                                  CAST(@WorkDate AS DATETIME2))
        FROM #ValidPlans vp
    ),
    Overlaps AS (
        SELECT
            w.PlanID,
            w.PlanEmployeeID,
            w.PlanType,
            w.OvertimeType,
            w.Factor,
            OverlapStart = CASE
                             WHEN @FirstPunchIn > w.PlanStartDT THEN @FirstPunchIn
                             ELSE w.PlanStartDT
                           END,
            OverlapEnd   = CASE
                             WHEN @LastPunchOut < w.PlanEndDT THEN @LastPunchOut
                             ELSE w.PlanEndDT
                           END,
            -- Minutos trabajados ANTES de que empezara la ventana planificada
            -- (llegó más temprano de lo planificado).
            BeforeMin    = CASE
                             WHEN @FirstPunchIn < w.PlanStartDT
                                  THEN DATEDIFF(MINUTE, @FirstPunchIn, w.PlanStartDT)
                             ELSE 0
                           END,
            -- Minutos trabajados DESPUÉS de que terminara la ventana planificada
            -- (se quedó más tiempo del planificado).
            AfterMin     = CASE
                             WHEN @LastPunchOut > w.PlanEndDT
                                  THEN DATEDIFF(MINUTE, w.PlanEndDT, @LastPunchOut)
                             ELSE 0
                           END
        FROM PlanWindows w
    )
    SELECT
        o.PlanID,
        o.PlanEmployeeID,
        o.PlanType,
        o.OvertimeType,
        o.Factor,
        ExecutedMinutes =
            CASE
                WHEN o.OverlapEnd > o.OverlapStart
                     THEN DATEDIFF(MINUTE, o.OverlapStart, o.OverlapEnd)
                ELSE 0
            END,
        -- 2026-07-06: minutos realmente trabajados FUERA de la ventana
        -- planificada (antes del inicio o después del fin del plan). Antes se
        -- descartaban en silencio por el recorte MIN/MAX de OverlapStart/End;
        -- ahora quedan visibles en HR.tbl_TimePlanningExecution.ExceededMinutes
        -- en vez de perderse.
        ExceededMinutes = o.BeforeMin + o.AfterMin
    INTO #ExecPlans
    FROM Overlaps o;

    DELETE FROM #ExecPlans
    WHERE ExecutedMinutes <= 0;

    IF NOT EXISTS (SELECT 1 FROM #ExecPlans)
    BEGIN
        IF @Debug = 1 
            PRINT 'No hubo minutos realmente trabajados dentro de las ventanas de los planes.';
        
        UPDATE HR.tbl_AttendanceCalculations
        SET OvertimeMinutes  = 0,
            RecoveryExecutedMinutes = 0
        WHERE EmployeeID = @EmployeeID
          AND WorkDate   = @WorkDate
          AND JourneyNumber = @JourneyNumber;

        RETURN;
    END;

    IF @Debug = 1
    BEGIN
        DECLARE @CountExecPlans INT;
        SELECT @CountExecPlans = COUNT(*) FROM #ExecPlans;
        PRINT 'Planes con minutos ejecutados: ' 
              + CAST(@CountExecPlans AS VARCHAR(12));
    END;

    --------------------------------------------------------------------
    -- 7) Totalizar minutos por tipo (Overtime / Recovery)
    --------------------------------------------------------------------
    DECLARE @TotalOvertimeMin INT = 0,
            @TotalRecoveryMin INT = 0;

    SELECT
        @TotalOvertimeMin = ISNULL(SUM(CASE WHEN PlanType = 'Overtime' THEN ExecutedMinutes ELSE 0 END), 0),
        @TotalRecoveryMin = ISNULL(SUM(CASE WHEN PlanType = 'Recovery' THEN ExecutedMinutes ELSE 0 END), 0)
    FROM #ExecPlans;

    IF @Debug = 1
    BEGIN
        PRINT 'Minutos ejecutados Overtime:  ' + CAST(@TotalOvertimeMin AS VARCHAR(12));
        PRINT 'Minutos ejecutados Recovery: ' + CAST(@TotalRecoveryMin AS VARCHAR(12));
    END;

    -- Fase 4 punto 4.2: tipo/factor real de horas extra a consolidar, en vez de
    -- hardcodear 'Ordinaria'/1.0. Si el día tuvo más de un plan de Overtime con
    -- tipos distintos (ej. Ordinaria + Feriado), se toma el de mayor Factor
    -- (Feriado gana sobre Ordinaria) — simplificación deliberada, tbl_Overtime
    -- solo admite una fila por EmployeeID+WorkDate.
    -- 2026-07-06 (punto 6): se captura también el PlanEmployeeID "ganador" para
    -- trazabilidad en tbl_Overtime. Si hubiera más de un plan de Overtime el
    -- mismo día (no se encontró ningún caso real hasta ahora), representa el
    -- plan que ganó el desempate por Factor, NO todos los que contribuyeron
    -- ese día — la fila de tbl_Overtime sigue siendo una sola por EmployeeID+WorkDate.
    DECLARE @OvertimeTypeUsed NVARCHAR(50) = 'Ordinaria',
            @OvertimeFactorUsed DECIMAL(5,2) = 1.0,
            @WinningPlanEmployeeID INT = NULL;

    SELECT TOP 1
        @OvertimeTypeUsed      = ISNULL(OvertimeType, 'Ordinaria'),
        @OvertimeFactorUsed    = ISNULL(Factor, 1.0),
        @WinningPlanEmployeeID = PlanEmployeeID
    FROM #ExecPlans
    WHERE PlanType = 'Overtime'
    ORDER BY ISNULL(Factor, 1.0) DESC, ExecutedMinutes DESC;

    --------------------------------------------------------------------
    -- 8) Actualizar tbl_AttendanceCalculations con minutos verificados
    --------------------------------------------------------------------
    -- 2026-07-06: OvertimeMinutes sigue siendo el monto final autorizado/pagado
    -- (correcto, no cambia). RecoveryExecutedMinutes (antes "recoveredMinutes")
    -- es un campo DISTINTO al RecoveredMinutes que llena sp_ProcessAttendanceRecoveryDay
    -- desde tbl_TimeRecoveryLogs — este representa minutos ejecutados contra un
    -- plan de tbl_TimePlanning (PlanType='Recovery'), que abonan a
    -- tbl_TimeBalances.RecoveryPendingMin (paso 9), NO perdonan la ausencia del
    -- día. Antes de este fix, este UPDATE pisaba por error RecoveredMinutes
    -- (el campo de Recovery Day), perdiendo esa información sin afectar el
    -- cálculo real de AbsentMinutes (que ya se había aplicado antes en el
    -- pipeline). Ver Database/ATTENDANCE_PIPELINE.md para el detalle completo.
    UPDATE HR.tbl_AttendanceCalculations
    SET OvertimeMinutes         = @TotalOvertimeMin,
        RecoveryExecutedMinutes = @TotalRecoveryMin
    WHERE EmployeeID = @EmployeeID
      AND WorkDate   = @WorkDate
      AND JourneyNumber = @JourneyNumber;

    IF @Debug = 1
        PRINT 'Actualizados OvertimeMinutes y RecoveryExecutedMinutes en HR.tbl_AttendanceCalculations.';

    --------------------------------------------------------------------
    -- 9) Actualizar saldo de recuperación en HR.tbl_TimeBalances
    --------------------------------------------------------------------
    IF @TotalRecoveryMin > 0
    BEGIN
        IF EXISTS (SELECT 1 FROM HR.tbl_TimeBalances WHERE EmployeeID = @EmployeeID)
        BEGIN
            UPDATE HR.tbl_TimeBalances
            SET RecoveryPendingMin = CASE 
                                        WHEN RecoveryPendingMin - @TotalRecoveryMin < 0 
                                             THEN 0 
                                        ELSE RecoveryPendingMin - @TotalRecoveryMin 
                                     END,
                LastUpdated        = SYSDATETIME()
            WHERE EmployeeID = @EmployeeID;

            IF @Debug = 1
                PRINT 'Actualizado HR.tbl_TimeBalances.RecoveryPendingMin para el empleado.';
        END
        ELSE
        BEGIN
            IF @Debug = 1
                PRINT 'No existe fila en HR.tbl_TimeBalances para el empleado. No se descuenta RecoveryPendingMin.';
        END
    END;

    --------------------------------------------------------------------
    -- 10) Registrar ejecución en HR.tbl_TimePlanningExecution
    --------------------------------------------------------------------
    MERGE HR.tbl_TimePlanningExecution AS T
    USING (
        SELECT
            ep.PlanEmployeeID,
            @WorkDate AS WorkDate,
            ep.ExecutedMinutes,
            ep.ExceededMinutes,
            ep.PlanType
        FROM #ExecPlans ep
    ) AS S
    ON T.PlanEmployeeID = S.PlanEmployeeID
       AND T.WorkDate   = S.WorkDate
    WHEN MATCHED THEN
        UPDATE SET
            T.TotalMinutes    = S.ExecutedMinutes,
            T.OvertimeMinutes = CASE WHEN S.PlanType = 'Overtime' THEN S.ExecutedMinutes ELSE 0 END,
            T.RegularMinutes  = CASE WHEN S.PlanType = 'Recovery' THEN S.ExecutedMinutes ELSE T.RegularMinutes END,
            T.ExceededMinutes = S.ExceededMinutes
    WHEN NOT MATCHED THEN
        INSERT (PlanEmployeeID, WorkDate, StartTime, EndTime, TotalMinutes, RegularMinutes, OvertimeMinutes, NightMinutes, HolidayMinutes, ExceededMinutes, CreatedAt)
        VALUES (
            S.PlanEmployeeID,
            S.WorkDate,
            NULL,
            NULL,
            S.ExecutedMinutes,
            CASE WHEN S.PlanType = 'Recovery' THEN S.ExecutedMinutes ELSE 0 END,
            CASE WHEN S.PlanType = 'Overtime' THEN S.ExecutedMinutes ELSE 0 END,
            0,
            0,
            S.ExceededMinutes,
            SYSDATETIME()
        );

    IF @Debug = 1
        PRINT 'Actualizada/insertada ejecución en HR.tbl_TimePlanningExecution.';

    --------------------------------------------------------------------
    -- 10.5) Fase 4 punto 4.3: poblar ActualMinutes/ActualHours en
    --       HR.tbl_TimePlanningEmployees (antes era un campo muerto,
    --       siempre 0). Se RECALCULA desde HR.tbl_TimePlanningExecution
    --       (que ya es idempotente por día vía el MERGE anterior) en vez
    --       de sumar incrementalmente, para que reprocesar el mismo día
    --       varias veces no duplique el acumulado.
    --------------------------------------------------------------------
    UPDATE pe
    SET pe.ActualMinutes = agg.TotalMin,
        pe.ActualHours   = CAST(agg.TotalMin AS DECIMAL(10,2)) / 60.0
    FROM HR.tbl_TimePlanningEmployees pe
    CROSS APPLY (
        SELECT SUM(te.TotalMinutes) AS TotalMin
        FROM HR.tbl_TimePlanningExecution te
        WHERE te.PlanEmployeeID = pe.PlanEmployeeID
    ) agg
    WHERE pe.PlanEmployeeID IN (SELECT DISTINCT PlanEmployeeID FROM #ExecPlans);

    IF @Debug = 1
        PRINT 'Recalculado ActualMinutes/ActualHours en HR.tbl_TimePlanningEmployees.';

    --------------------------------------------------------------------
    -- 10.6) Fase 1 (2026-10-12): transición automática de EmployeeStatusTypeID
    --       (EMPLOYEE_PLAN_STATUS) según Actual vs Assigned, ahora que ActualMinutes
    --       ya quedó recalculado arriba. Resuelto por Name, no por TypeID (IDENTITY
    --       varía entre ambientes). Cancelado nunca se pisa (solo manual).
    --------------------------------------------------------------------
    DECLARE @StatusEnProceso INT = (SELECT TypeID FROM HR.ref_Types WHERE Category = 'EMPLOYEE_PLAN_STATUS' AND Name = 'En Proceso');
    DECLARE @StatusEjecutado INT = (SELECT TypeID FROM HR.ref_Types WHERE Category = 'EMPLOYEE_PLAN_STATUS' AND Name = 'Ejecutado');
    DECLARE @StatusCancelado INT = (SELECT TypeID FROM HR.ref_Types WHERE Category = 'EMPLOYEE_PLAN_STATUS' AND Name = 'Cancelado');

    UPDATE pe
    SET pe.EmployeeStatusTypeID = CASE
            WHEN pe.EmployeeStatusTypeID = @StatusCancelado THEN pe.EmployeeStatusTypeID
            WHEN (ISNULL(pe.AssignedHours, 0) * 60 + ISNULL(pe.AssignedMinutes, 0)) > 0
                 AND pe.ActualMinutes >= (ISNULL(pe.AssignedHours, 0) * 60 + ISNULL(pe.AssignedMinutes, 0))
                THEN @StatusEjecutado
            WHEN pe.ActualMinutes > 0 THEN @StatusEnProceso
            ELSE pe.EmployeeStatusTypeID
        END
    FROM HR.tbl_TimePlanningEmployees pe
    WHERE pe.PlanEmployeeID IN (SELECT DISTINCT PlanEmployeeID FROM #ExecPlans);

    IF @Debug = 1
        PRINT 'Actualizado EmployeeStatusTypeID (Asignado/En Proceso/Ejecutado) en HR.tbl_TimePlanningEmployees.';

    --------------------------------------------------------------------
    -- 11) Consolidar horas extra en HR.tbl_Overtime (solo Overtime)
    --------------------------------------------------------------------
    IF @TotalOvertimeMin > 0
    BEGIN
        -- Fase 4 punto 4.4: tope opcional (NULL = sin tope, sin efecto hoy).
        -- Trunca solo lo que se PAGA (tbl_Overtime); tbl_AttendanceCalculations
        -- y tbl_TimePlanningExecution ya quedaron con el minuto real ejecutado
        -- (pasos 8 y 10), sin recortar — no se oculta el dato real, solo se topa
        -- lo facturable.
        DECLARE @MaxDailyMinutes  INT = NULL,
                @MaxWeeklyMinutes INT = NULL;

        SELECT
            @MaxDailyMinutes  = MaxDailyMinutes,
            @MaxWeeklyMinutes = MaxWeeklyMinutes
        FROM HR.tbl_OvertimeConfig
        WHERE OvertimeType = @OvertimeTypeUsed;

        DECLARE @PayableOvertimeMin INT = @TotalOvertimeMin;

        IF @MaxDailyMinutes IS NOT NULL AND @PayableOvertimeMin > @MaxDailyMinutes
            SET @PayableOvertimeMin = @MaxDailyMinutes;

        IF @MaxWeeklyMinutes IS NOT NULL
        BEGIN
            -- Semana = lunes a domingo (independiente de @@DATEFIRST: el día 0 de
            -- SQL Server, 1900-01-01, fue lunes, así que DATEDIFF(WEEK,0,fecha)
            -- siempre alinea a lunes sin importar la config de sesión).
            DECLARE @WeekStart DATE = DATEADD(WEEK, DATEDIFF(WEEK, 0, @WorkDate), 0);
            DECLARE @WeekEnd   DATE = DATEADD(DAY, 6, @WeekStart);
            DECLARE @AlreadyPaidThisWeekMin INT = 0;

            SELECT @AlreadyPaidThisWeekMin = ISNULL(SUM(Hours * 60), 0)
            FROM HR.tbl_Overtime
            WHERE EmployeeID = @EmployeeID
              AND WorkDate BETWEEN @WeekStart AND @WeekEnd
              AND WorkDate <> @WorkDate;

            DECLARE @RemainingWeeklyMin INT = @MaxWeeklyMinutes - @AlreadyPaidThisWeekMin;
            IF @RemainingWeeklyMin < 0 SET @RemainingWeeklyMin = 0;

            IF @PayableOvertimeMin > @RemainingWeeklyMin
                SET @PayableOvertimeMin = @RemainingWeeklyMin;
        END;

        DECLARE @HoursOT DECIMAL(5,2) = CAST(@PayableOvertimeMin AS DECIMAL(10,2)) / 60.0;

        MERGE HR.tbl_Overtime AS T
        USING (
            SELECT
                @EmployeeID             AS EmployeeID,
                @WorkDate               AS WorkDate,
                @HoursOT                AS Hours,
                @OvertimeTypeUsed       AS OvertimeType,
                @OvertimeFactorUsed     AS Factor,
                @WinningPlanEmployeeID  AS PlanEmployeeID
        ) AS S
        ON T.EmployeeID = S.EmployeeID
           AND T.WorkDate = S.WorkDate
        WHEN MATCHED THEN
            UPDATE SET
                T.Hours          = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.Hours          ELSE S.Hours END,
                T.ActualHours    = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.ActualHours    ELSE S.Hours END,
                T.OvertimeType   = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.OvertimeType   ELSE S.OvertimeType END,
                T.Factor         = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.Factor         ELSE S.Factor END,
                T.PlanEmployeeID = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.PlanEmployeeID ELSE S.PlanEmployeeID END,
                -- 2026-07-06 (Fase 3): siempre 57=LOSEP, único régimen que genera horas extra.
                T.LaborRegimeId  = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.LaborRegimeId  ELSE 57 END,
                T.Status         = CASE WHEN T.Status IN ('APPROVED','PAID') THEN T.Status         ELSE 'EXECUTED' END
        WHEN NOT MATCHED THEN
            INSERT (EmployeeID, WorkDate, OvertimeType, Hours, Status, Factor, ActualHours, PaymentAmount, PlanEmployeeID, LaborRegimeId, CreatedAt)
            VALUES (S.EmployeeID, S.WorkDate, S.OvertimeType, S.Hours, 'EXECUTED', S.Factor, S.Hours, 0, S.PlanEmployeeID, 57, SYSDATETIME());

        IF @Debug = 1
            PRINT 'Actualizada/insertada consolidación en HR.tbl_Overtime.';
    END
    ELSE
    BEGIN
        IF @Debug = 1
            PRINT 'No se registran horas en HR.tbl_Overtime porque no hubo minutos de Overtime ejecutados.';
    END;

    --------------------------------------------------------------------
    -- 12) FIN
    --------------------------------------------------------------------
    IF @Debug = 1 
        PRINT 'sp_ProcessTimePlanningForEmployeeDay FIN - EmpID=' 
              + CAST(@EmployeeID AS VARCHAR(10)) 
              + ' Fecha=' + CONVERT(VARCHAR(10), @WorkDate, 120);
END;


GO
CREATE OR ALTER   VIEW HR.vw_LeaveWindows AS
SELECT v.EmployeeID, v.StartDate AS FromDT, DATEADD(DAY,1,v.EndDate) AS ToDT, 'VACATION' AS LeaveType
FROM HR.tbl_Vacations v WHERE v.Status IN ('Planned','InProgress')
UNION ALL
SELECT p.EmployeeID, p.StartDate,
       CASE WHEN CAST(p.StartDate AS TIME) = '00:00:00' AND CAST(p.EndDate AS TIME) = '00:00:00'
                 AND (p.HourTaken IS NULL OR p.HourTaken = 0
                      OR p.HourTaken >= ISNULL((SELECT TOP 1 TRY_CAST(Pvalues AS INT) FROM HR.tbl_Parameters WHERE Name = 'WORK_MINUTES_PER_DAY' AND IsActive = 1), 480))
            THEN DATEADD(DAY, 1, p.EndDate) ELSE p.EndDate END,
       'PERMISSION'
FROM HR.tbl_Permissions p WHERE p.Status='Approved';


GO
