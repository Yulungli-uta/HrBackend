/* Definiciones ORIGINALES (antes del script 80) de HR.sp_ProcessAttendanceBaseDay, HR.sp_ProcessAttendanceRunDate y HR.sp_ProcessAttendanceRecoveryDay. Para revertir: ejecutar este archivo con sqlcmd -I (cada bloque usa CREATE OR ALTER). */
GO

-- [sp_ProcessAttendanceBaseDay]
/*-----  HR.sp_ProcessAttendanceBaseDay -*/
CREATE OR ALTER    PROCEDURE HR.sp_ProcessAttendanceBaseDay
(
    @EmployeeID INT,
    @WorkDate DATE,
    @GraceMin INT,
    @OTMin INT,
    @NightStart TIME,
    @NightEnd TIME,
    @ContractType NVARCHAR(100) = NULL,
    @IsHoliday BIT = 0,
    @IsWeekend BIT = 0,
    @ScheduleID INT = NULL,
    @EntryTime TIME = NULL,
    @ExitTime TIME = NULL,
    @HasLunch BIT = NULL,
    @LunchStartT TIME = NULL,
    @LunchEndT TIME = NULL,
    -- 2026-09-09: turno doble de guardias (mismo guardia, 2 jornadas el mismo
    -- WorkDate) y horarios especiales de empleados (sustituto/maternidad/
    -- lactancia/otro, ver HR.tbl_EmployeeSpecialSchedules).
    @JourneyNumber INT = 1,
    @EmployeeSpecialScheduleId INT = NULL,
    -- Capa la ventana de captura de picadas (+/-4h) para que no cruce hacia la
    -- jornada vecina cuando el mismo guardia tiene 2 turnos el mismo día
    -- (hallazgo real: con turnos cercanos, las ventanas de +/-4h se traslapan
    -- y una picada suelta podría contarse en ambas jornadas). NULL = sin tope,
    -- comportamiento igual que siempre para todo el resto del personal.
    @WindowStartCap DATETIME2 = NULL,
    @WindowEndCap DATETIME2 = NULL,
    -- 2026-09-22: cuando viene en 1, pone RequiredMinutes en 0 en fin de
    -- semana/feriado (evita la "ausencia fantasma" de 480 min en sábados y
    -- domingos para personal de horario fijo). Default 0 = comportamiento
    -- exacto de siempre. Solo lo activa sp_ProcessAttendanceRunDate (personal
    -- de horario fijo); sp_ProcessGuardAttendanceDate NUNCA lo pasa — para
    -- guardias, BaseDay solo se invoca cuando ya existe un turno real
    -- planificado ese día (GuardShiftPlanning), así que fin de semana no
    -- implica "no laborable" para ellos.
    @SuppressRequiredOnNonWorkday BIT = 0
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    /**********************************************************************
      PROCEDIMIENTO: HR.sp_ProcessAttendanceBaseDay
      DESCRIPCIÓN:
          Calcula la asistencia base de un empleado en una fecha específica.

      RESPONSABILIDADES:
          - Obtener horario vigente del empleado
          - Obtener marcaciones del día
          - Calcular minutos trabajados
          - Calcular minutos dentro y fuera del horario
          - Calcular atrasos bruto/neto
          - Calcular ausencia, salida anticipada, nocturnidad y feriado
          - Persistir snapshot del horario aplicado
          - Crear/actualizar HR.tbl_AttendanceCalculations

      NOTAS:
          - No aplica permisos, vacaciones ni justificaciones.
          - No calcula recovery ni planning.
          - Los minutos de gracia se leen desde HR.tbl_Parameters.
    **********************************************************************/

    /*
       Si el horario ya fue precargado por HR.sp_ProcessAttendanceRunDate,
       se usa directamente. Si no, se hace fallback a la consulta original.
    */
    IF @ScheduleID IS NULL AND @EntryTime IS NULL
    BEGIN
        SELECT TOP 1
            @ScheduleID  = es.ScheduleID,
            @EntryTime   = s.EntryTime,
            @ExitTime    = s.ExitTime,
            @HasLunch    = s.HasLunchBreak,
            @LunchStartT = s.LunchStart,
            @LunchEndT   = s.LunchEnd
        FROM HR.tbl_EmployeeSchedules es
        INNER JOIN HR.tbl_Schedules s
            ON s.ScheduleID = es.ScheduleID
        WHERE es.EmployeeID = @EmployeeID
          AND es.ValidFrom <= @WorkDate
          AND (es.ValidTo IS NULL OR es.ValidTo >= @WorkDate)
        ORDER BY es.ValidFrom DESC, es.EmpScheduleID DESC;
    END;

    IF @EntryTime IS NULL
        RETURN;

    DECLARE
        @BaseDate      DATETIME2 = CAST(@WorkDate AS DATETIME2),
        @ShiftStart    DATETIME2,
        @ShiftEnd      DATETIME2,
        @LunchStart    DATETIME2 = NULL,
        @LunchEnd      DATETIME2 = NULL,
        @NightStartDT  DATETIME2 = NULL,
        @NightEndDT    DATETIME2 = NULL,
        @RequiredMin   INT       = 0;

    SET @ShiftStart = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @EntryTime), @BaseDate);

    IF (@ExitTime <= @EntryTime)
        SET @ShiftEnd = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @ExitTime), DATEADD(DAY, 1, @BaseDate));
    ELSE
        SET @ShiftEnd = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @ExitTime), @BaseDate);

    IF (@HasLunch = 1 AND @LunchStartT IS NOT NULL AND @LunchEndT IS NOT NULL)
    BEGIN
        SET @LunchStart = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @LunchStartT), @BaseDate);
        SET @LunchEnd   = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @LunchEndT), @BaseDate);

        IF (@LunchEndT <= @LunchStartT)
            SET @LunchEnd = DATEADD(DAY, 1, @LunchEnd);
    END;

    /* ------------------------------------------------------------------
       PUNTO 9 — Partición en 2 jornadas (mañana/tarde).
       Guardia de seguridad: solo se activa si el almuerzo es confiable
       (no NULL, cae dentro del turno y dura 4h o menos). Si los datos
       de almuerzo están mal cargados (ej. LunchEnd<=LunchStart por error
       de captura, que ya se interpretó arriba como cruce de medianoche),
       @SplitJourneys queda en 0 y el cálculo cae al camino de jornada
       única de siempre (comportamiento sin cambios).
    ------------------------------------------------------------------ */
    DECLARE @SplitJourneys BIT = 0;

    IF (@HasLunch = 1 AND @LunchStart IS NOT NULL AND @LunchEnd IS NOT NULL
        AND @LunchStart >= @ShiftStart AND @LunchEnd <= @ShiftEnd
        AND DATEDIFF(MINUTE, @LunchStart, @LunchEnd) BETWEEN 1 AND 240)
        SET @SplitJourneys = 1;

    IF (@NightStart IS NOT NULL AND @NightEnd IS NOT NULL)
    BEGIN
        SET @NightStartDT = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @NightStart), @BaseDate);

        IF (@NightEnd > @NightStart)
            SET @NightEndDT = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @NightEnd), @BaseDate);
        ELSE
            SET @NightEndDT = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), @NightEnd), DATEADD(DAY, 1, @BaseDate));
    END;

    SET @RequiredMin = DATEDIFF(MINUTE, @ShiftStart, @ShiftEnd)
                     - CASE
                           WHEN @HasLunch = 1 AND @LunchStart IS NOT NULL AND @LunchEnd IS NOT NULL
                               THEN DATEDIFF(MINUTE, @LunchStart, @LunchEnd)
                           ELSE 0
                       END;

    IF @RequiredMin < 0 SET @RequiredMin = 0;

    -- 2026-09-22: fin de semana/feriado sin turno real planificado (guardias
    -- nunca llegan aquí en ese caso, ver comentario del parámetro) = no
    -- laborable, no se exige nada ni se genera ausencia.
    IF (@SuppressRequiredOnNonWorkday = 1 AND (@IsWeekend = 1 OR @IsHoliday = 1))
        SET @RequiredMin = 0;

    DECLARE
        @RequiredMorningMin   INT = 0,
        @RequiredAfternoonMin INT = 0;

    IF (@SplitJourneys = 1)
    BEGIN
        SET @RequiredMorningMin   = DATEDIFF(MINUTE, @ShiftStart, @LunchStart);
        SET @RequiredAfternoonMin = DATEDIFF(MINUTE, @LunchEnd, @ShiftEnd);
        IF @RequiredMorningMin   < 0 SET @RequiredMorningMin   = 0;
        IF @RequiredAfternoonMin < 0 SET @RequiredAfternoonMin = 0;
    END;

    DECLARE
        @WindowStart DATETIME2 = DATEADD(HOUR, -4, @ShiftStart),
        @WindowEnd   DATETIME2 = DATEADD(HOUR,  4, @ShiftEnd);

    -- Turno doble: no dejar que la ventana de un guardia se meta en el turno
    -- real de la otra jornada del mismo día (ver nota del parámetro arriba).
    IF (@WindowStartCap IS NOT NULL AND @WindowStart < @WindowStartCap)
        SET @WindowStart = @WindowStartCap;
    IF (@WindowEndCap IS NOT NULL AND @WindowEnd > @WindowEndCap)
        SET @WindowEnd = @WindowEndCap;

    DROP TABLE IF EXISTS #Punches;
    DROP TABLE IF EXISTS #Segments;

    ;WITH PunchesOrdered AS
    (
        SELECT
            ap.PunchTime,
            ap.PunchType,
            ROW_NUMBER() OVER (ORDER BY ap.PunchTime) AS rn
        FROM HR.tbl_AttendancePunches ap
        WHERE ap.EmployeeID = @EmployeeID
          AND ap.PunchTime >= @WindowStart
          AND ap.PunchTime <= @WindowEnd
    )
    SELECT *
    INTO #Punches
    FROM PunchesOrdered;

    IF EXISTS (SELECT 1 FROM #Punches)
    BEGIN
        DECLARE @PunchCount INT;
        SELECT @PunchCount = COUNT(*) FROM #Punches;

        IF @HasLunch = 1
           AND @PunchCount = 3
           AND @LunchStart IS NOT NULL
           AND @LunchEnd IS NOT NULL
        BEGIN
            DECLARE @t1 DATETIME2, @t2 DATETIME2, @t3 DATETIME2;

            SELECT
                @t1 = MIN(CASE WHEN rn = 1 THEN PunchTime END),
                @t2 = MIN(CASE WHEN rn = 2 THEN PunchTime END),
                @t3 = MIN(CASE WHEN rn = 3 THEN PunchTime END)
            FROM #Punches;

            IF (@t1 < @LunchStart AND @t2 >= @LunchEnd AND @t3 > @t2)
                DELETE FROM #Punches WHERE rn = 1;
        END;
    END;

    ;WITH P AS
    (
        SELECT
            PunchTime,
            PunchType,
            rn,
            LAG(PunchTime) OVER (ORDER BY PunchTime) AS PrevTime,
            LAG(PunchType) OVER (ORDER BY PunchTime) AS PrevType
        FROM #Punches
    )
    SELECT
        PrevTime AS StartTime,
        PunchTime AS EndTime
    INTO #Segments
    FROM P
    WHERE PrevType = 'In'
      AND PunchType = 'Out'
      AND PunchTime > PrevTime;

    DECLARE
        @FirstIn DATETIME2 = NULL,
        @LastOut DATETIME2 = NULL,
        @TotalWorkedSegments FLOAT = 0,
        @InsideShift FLOAT = 0,
        @InsideWorkBands FLOAT = 0,
        @InsideBlock1Sum FLOAT = 0,
        @InsideBlock2Sum FLOAT = 0,
        @NightMinutes INT = 0,
        @InsideMinutes FLOAT = 0,
        @OutsideMinutes FLOAT = 0,
        @AbsentMinutes INT = 0,
        @MinutesLate INT = 0,
        @TardinessMin INT = 0,
        @EarlyLeaveMinutes INT = 0,
        @OvertimeWithinSchedule FLOAT = 0,
        @OvertimeMinutes INT = 0,
        @RegularMinutes INT = 0,
        @OffScheduleMin INT = 0,
        @TotalWorkedMinutes INT = 0,
        @FoodSubsidy INT = 0,
        @HolidayMinutes INT = 0,
        @FirstInInside DATETIME2 = NULL,
        @MorningHasSegment BIT = 0,
        @AfternoonHasSegment BIT = 0,
        @MorningLateRaw INT = 0,
        @AfternoonLateRaw INT = 0,
        @MorningTardiness INT = 0,
        @AfternoonTardiness INT = 0;

    IF EXISTS (SELECT 1 FROM #Segments)
    BEGIN
        SELECT
            @FirstIn = MIN(StartTime),
            @LastOut = MAX(EndTime)
        FROM #Segments;

        ;WITH SegCalc AS
        (
            SELECT
                StartTime,
                EndTime,
                CAST(DATEDIFF(MINUTE, StartTime, EndTime) AS FLOAT) AS SegmentMinutes,

                CASE
                    WHEN EndTime <= @ShiftStart OR StartTime >= @ShiftEnd THEN 0
                    ELSE CAST(DATEDIFF(
                        MINUTE,
                        CASE WHEN StartTime > @ShiftStart THEN StartTime ELSE @ShiftStart END,
                        CASE WHEN EndTime   < @ShiftEnd   THEN EndTime   ELSE @ShiftEnd   END
                    ) AS FLOAT)
                END AS InsideShiftMinutes,

                CASE
                    WHEN @HasLunch = 0 OR @LunchStart IS NULL THEN 0
                    WHEN EndTime <= @ShiftStart OR StartTime >= @LunchStart THEN 0
                    ELSE CAST(DATEDIFF(
                        MINUTE,
                        CASE WHEN StartTime > @ShiftStart THEN StartTime ELSE @ShiftStart END,
                        CASE WHEN EndTime   < @LunchStart THEN EndTime   ELSE @LunchStart END
                    ) AS FLOAT)
                END AS InsideBlock1,

                CASE
                    WHEN @HasLunch = 0 OR @LunchEnd IS NULL THEN 0
                    WHEN EndTime <= @LunchEnd OR StartTime >= @ShiftEnd THEN 0
                    ELSE CAST(DATEDIFF(
                        MINUTE,
                        CASE WHEN StartTime > @LunchEnd THEN StartTime ELSE @LunchEnd END,
                        CASE WHEN EndTime   < @ShiftEnd THEN EndTime   ELSE @ShiftEnd END
                    ) AS FLOAT)
                END AS InsideBlock2,

                CASE
                    WHEN @NightStartDT IS NULL OR @NightEndDT IS NULL THEN 0
                    WHEN EndTime <= @NightStartDT OR StartTime >= @NightEndDT THEN 0
                    ELSE CAST(DATEDIFF(
                        MINUTE,
                        CASE WHEN StartTime > @NightStartDT THEN StartTime ELSE @NightStartDT END,
                        CASE WHEN EndTime   < @NightEndDT   THEN EndTime   ELSE @NightEndDT   END
                    ) AS FLOAT)
                END AS NightMinutes
            FROM #Segments
        )
        SELECT
            @TotalWorkedSegments = ISNULL(SUM(SegmentMinutes), 0),
            @InsideShift         = ISNULL(SUM(InsideShiftMinutes), 0),
            @InsideWorkBands     = ISNULL(SUM(InsideBlock1 + InsideBlock2), 0),
            @InsideBlock1Sum     = ISNULL(SUM(InsideBlock1), 0),
            @InsideBlock2Sum     = ISNULL(SUM(InsideBlock2), 0),
            @NightMinutes        = ISNULL(CAST(SUM(NightMinutes) AS INT), 0)
        FROM SegCalc;

        IF (@HasLunch = 1 AND @LunchStart IS NOT NULL AND @LunchEnd IS NOT NULL)
            SET @InsideMinutes = @InsideWorkBands;
        ELSE
            SET @InsideMinutes = @InsideShift;

        SET @OutsideMinutes = @TotalWorkedSegments - @InsideMinutes;
        IF @OutsideMinutes < 0 SET @OutsideMinutes = 0;

        /* PUNTO 9: qué jornada tiene al menos un segmento de marcación
           (solo se evalúa cuando la partición en 2 jornadas está activa). */
        IF (@SplitJourneys = 1)
        BEGIN
            SET @MorningHasSegment = CASE WHEN EXISTS (
                SELECT 1 FROM #Segments WHERE EndTime > @ShiftStart AND StartTime < @LunchStart
            ) THEN 1 ELSE 0 END;

            SET @AfternoonHasSegment = CASE WHEN EXISTS (
                SELECT 1 FROM #Segments WHERE EndTime > @LunchEnd AND StartTime < @ShiftEnd
            ) THEN 1 ELSE 0 END;
        END;

        /* PUNTO 9 — AUSENCIA: con partición en 2 jornadas, cada jornada
           contribuye a la ausencia de forma independiente (si a una le
           falta cobertura, no se penaliza el día completo). Sin partición
           válida, se mantiene el cálculo combinado de siempre. */
        IF (@SplitJourneys = 1)
        BEGIN
            SET @AbsentMinutes =
                (CASE WHEN @InsideBlock1Sum < @RequiredMorningMin
                      THEN @RequiredMorningMin - CAST(@InsideBlock1Sum AS INT) ELSE 0 END)
              + (CASE WHEN @InsideBlock2Sum < @RequiredAfternoonMin
                      THEN @RequiredAfternoonMin - CAST(@InsideBlock2Sum AS INT) ELSE 0 END);
        END
        ELSE
        BEGIN
            IF (@InsideMinutes < @RequiredMin)
                SET @AbsentMinutes = @RequiredMin - CAST(@InsideMinutes AS INT);
            ELSE
                SET @AbsentMinutes = 0;
        END;

        /* PUNTO 9 — TARDANZA / SALIDA ANTICIPADA: con partición en 2
           jornadas, cada una se evalúa contra su propio inicio/fin, y
           solo si tiene al menos un segmento (si no tiene marcación ya
           se contó como ausencia arriba, no se duplica como atraso). */
        IF (@SplitJourneys = 1)
        BEGIN
            IF (@MorningHasSegment = 1)
            BEGIN
                SELECT TOP 1 @FirstInInside =
                    CASE WHEN s.StartTime <= @ShiftStart AND s.EndTime > @ShiftStart THEN @ShiftStart ELSE s.StartTime END
                FROM #Segments s
                WHERE s.EndTime > @ShiftStart AND s.StartTime < @LunchStart
                ORDER BY s.StartTime;

                IF (@FirstInInside IS NOT NULL)
                BEGIN
                    SET @MorningLateRaw = DATEDIFF(MINUTE, @ShiftStart, @FirstInInside);
                    IF @MorningLateRaw < 0 SET @MorningLateRaw = 0;
                END;
            END;

            SET @FirstInInside = NULL;

            IF (@AfternoonHasSegment = 1)
            BEGIN
                SELECT TOP 1 @FirstInInside =
                    CASE WHEN s.StartTime <= @LunchEnd AND s.EndTime > @LunchEnd THEN @LunchEnd ELSE s.StartTime END
                FROM #Segments s
                WHERE s.EndTime > @LunchEnd AND s.StartTime < @ShiftEnd
                ORDER BY s.StartTime;

                IF (@FirstInInside IS NOT NULL)
                BEGIN
                    SET @AfternoonLateRaw = DATEDIFF(MINUTE, @LunchEnd, @FirstInInside);
                    IF @AfternoonLateRaw < 0 SET @AfternoonLateRaw = 0;
                END;
            END;

            SET @MorningTardiness = @MorningLateRaw - @GraceMin;
            IF @MorningTardiness < 0 SET @MorningTardiness = 0;

            SET @AfternoonTardiness = @AfternoonLateRaw - @GraceMin;
            IF @AfternoonTardiness < 0 SET @AfternoonTardiness = 0;

            SET @MinutesLate  = @MorningLateRaw + @AfternoonLateRaw;
            SET @TardinessMin = @MorningTardiness + @AfternoonTardiness;

            -- Salida anticipada: contra el fin de la tarde si tiene marcación;
            -- si la tarde no marcó pero la mañana sí, contra el fin de la mañana.
            IF (@AfternoonHasSegment = 1)
            BEGIN
                IF (@LastOut IS NOT NULL AND @LastOut < @ShiftEnd)
                    SET @EarlyLeaveMinutes = DATEDIFF(MINUTE, @LastOut, @ShiftEnd);
                ELSE
                    SET @EarlyLeaveMinutes = 0;
            END
            ELSE IF (@MorningHasSegment = 1)
            BEGIN
                IF (@LastOut IS NOT NULL AND @LastOut < @LunchStart)
                    SET @EarlyLeaveMinutes = DATEDIFF(MINUTE, @LastOut, @LunchStart);
                ELSE
                    SET @EarlyLeaveMinutes = 0;
            END
            ELSE
                SET @EarlyLeaveMinutes = 0;
        END
        ELSE
        BEGIN
            ;WITH FirstInInsideCTE AS
            (
                SELECT TOP 1
                    CASE
                        WHEN s.StartTime <= @ShiftStart AND s.EndTime > @ShiftStart THEN @ShiftStart
                        ELSE s.StartTime
                    END AS FirstInInside
                FROM #Segments s
                WHERE s.EndTime > @ShiftStart
                ORDER BY s.StartTime
            )
            SELECT @FirstInInside = FirstInInside
            FROM FirstInInsideCTE;

            IF (@FirstInInside IS NOT NULL)
            BEGIN
                SET @MinutesLate = DATEDIFF(MINUTE, @ShiftStart, @FirstInInside);
                IF @MinutesLate < 0 SET @MinutesLate = 0;
            END;

            SET @TardinessMin = @MinutesLate - @GraceMin;
            IF @TardinessMin < 0 SET @TardinessMin = 0;

            IF (@LastOut IS NOT NULL AND @LastOut < @ShiftEnd)
                SET @EarlyLeaveMinutes = DATEDIFF(MINUTE, @LastOut, @ShiftEnd);
            ELSE
                SET @EarlyLeaveMinutes = 0;
        END;

        IF (@InsideMinutes > @RequiredMin)
            SET @OvertimeWithinSchedule = @InsideMinutes - @RequiredMin;
        ELSE
            SET @OvertimeWithinSchedule = 0;

        IF (@OvertimeWithinSchedule < @OTMin)
            SET @OvertimeWithinSchedule = 0;

        SET @OffScheduleMin = CAST(@OutsideMinutes AS INT);
        SET @OvertimeMinutes = CAST(@OvertimeWithinSchedule + @OutsideMinutes AS INT);
        SET @RegularMinutes = CAST(@InsideMinutes - @OvertimeWithinSchedule AS INT);
        IF @RegularMinutes < 0 SET @RegularMinutes = 0;
        SET @TotalWorkedMinutes = CAST(@InsideMinutes + @OutsideMinutes AS INT);
    END
    ELSE
    BEGIN
        SET @AbsentMinutes = @RequiredMin;
    END;

    SET @HolidayMinutes =
        CASE WHEN @IsHoliday = 1 OR @IsWeekend = 1
             THEN @TotalWorkedMinutes
             ELSE 0
        END;

    IF (@ContractType = N'Código Trabajo' AND @RegularMinutes >= @RequiredMin)
        SET @FoodSubsidy = 1;
    ELSE
        SET @FoodSubsidy = 0;

    MERGE HR.tbl_AttendanceCalculations AS T
    USING (SELECT @EmployeeID AS EmployeeID, @WorkDate AS WorkDate, @JourneyNumber AS JourneyNumber) AS S
       ON T.EmployeeID = S.EmployeeID
      AND T.WorkDate   = S.WorkDate
      AND T.JourneyNumber = S.JourneyNumber
    WHEN MATCHED THEN
        UPDATE SET
            FirstPunchIn = @FirstIn,
            LastPunchOut = @LastOut,
            TotalWorkedMinutes = @TotalWorkedMinutes,
            RegularMinutes = @RegularMinutes,
            OvertimeMinutes = @OvertimeMinutes,
            -- 2026-07-06: se preserva aquí la detección automática (trabajado
            -- fuera de horario) ANTES de que sp_ProcessTimePlanningForEmployeeDay
            -- sobreescriba OvertimeMinutes más adelante en el pipeline con el
            -- monto verificado/autorizado (el que realmente se paga). Sin este
            -- campo, la detección original se perdía sin dejar rastro.
            DetectedOvertimeMinutes = @OvertimeMinutes,
            NightMinutes = @NightMinutes,
            HolidayMinutes = @HolidayMinutes,
            RequiredMinutes = @RequiredMin,
            ScheduledWorkedMin = CAST(@InsideMinutes AS INT),
            OffScheduleMin = @OffScheduleMin,
            AbsentMinutes = @AbsentMinutes,
            MinutesLate = @MinutesLate,
            TardinessMin = @TardinessMin,
            EarlyLeaveMinutes = @EarlyLeaveMinutes,

            PermissionMinutes = 0,
            VacationMinutes = 0,
            JustificationMinutes = 0,
            MedicalLeaveMinutes = 0,
            PaidLeaveMinutes = 0,
            UnpaidLeaveMinutes = 0,
            VacationDeductedMinutes = 0,
            RecoveredMinutes = 0,

            JustificationApply = 0,
            HasPermission = 0,
            HasVacation = 0,
            HasJustification = 0,
            HasMedicalLeave = 0,
            HasManualAdjustment = 0,

            FoodSubsidy = @FoodSubsidy,

            AppliedScheduleID = @ScheduleID,
            EmployeeSpecialScheduleId = @EmployeeSpecialScheduleId,
            ScheduledEntryTime = @EntryTime,
            ScheduledExitTime = @ExitTime,
            ScheduledLunchStart = @LunchStartT,
            ScheduledLunchEnd = @LunchEndT,
            ScheduledHasLunchBreak = ISNULL(@HasLunch, 0),
            ScheduledMinutes = @RequiredMin,

            Status = 'Approved',
            CalculatedAt = GETDATE(),
            CalculationSource = 'System',
            UpdatedAt = GETDATE()
    WHEN NOT MATCHED THEN
        INSERT
        (
            EmployeeID, WorkDate, JourneyNumber, FirstPunchIn, LastPunchOut,
            TotalWorkedMinutes, RegularMinutes, OvertimeMinutes, DetectedOvertimeMinutes,
            NightMinutes, HolidayMinutes,
            RequiredMinutes, ScheduledWorkedMin, OffScheduleMin, AbsentMinutes,
            MinutesLate, TardinessMin, EarlyLeaveMinutes,
            PermissionMinutes, VacationMinutes, JustificationMinutes,
            MedicalLeaveMinutes, PaidLeaveMinutes, UnpaidLeaveMinutes,
            VacationDeductedMinutes, RecoveredMinutes,
            JustificationApply, HasPermission, HasVacation,
            HasJustification, HasMedicalLeave, HasManualAdjustment,
            FoodSubsidy,
            AppliedScheduleID, EmployeeSpecialScheduleId, ScheduledEntryTime, ScheduledExitTime,
            ScheduledLunchStart, ScheduledLunchEnd, ScheduledHasLunchBreak, ScheduledMinutes,
            Status, CalculatedAt, CalculationVersion, CalculationSource, CreatedAt
        )
        VALUES
        (
            @EmployeeID, @WorkDate, @JourneyNumber, @FirstIn, @LastOut,
            @TotalWorkedMinutes, @RegularMinutes, @OvertimeMinutes, @OvertimeMinutes,
            @NightMinutes, @HolidayMinutes,
            @RequiredMin, CAST(@InsideMinutes AS INT), @OffScheduleMin, @AbsentMinutes,
            @MinutesLate, @TardinessMin, @EarlyLeaveMinutes,
            0, 0, 0,
            0, 0, 0,
            0, 0,
            0, 0, 0,
            0, 0, 0,
            @FoodSubsidy,
            @ScheduleID, @EmployeeSpecialScheduleId, @EntryTime, @ExitTime,
            @LunchStartT, @LunchEndT, ISNULL(@HasLunch, 0), @RequiredMin,
            'Approved', GETDATE(), 1, 'System', GETDATE()
        );

    DROP TABLE IF EXISTS #Segments;
    DROP TABLE IF EXISTS #Punches;
END;


GO

-- [sp_ProcessAttendanceRunDate]

/*---------HR.sp_ProcessAttendanceRunDate -----------*/
CREATE OR ALTER PROCEDURE HR.sp_ProcessAttendanceRunDate
(
    @WorkDate         DATE,
    @Debug            BIT = 0,
    -- 2026-07-03: filtro opcional. NULL = comportamiento actual (todos los
    -- empleados activos con horario vigente ese día). Con valor, acota el
    -- reproceso a un solo empleado. Nombre distinto a la variable interna
    -- @EmployeeID (usada como cursor del loop) para no colisionar con ella.
    @FilterEmployeeID INT = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    /**********************************************************************
      PROCEDIMIENTO: HR.sp_ProcessAttendanceRunDate

      DESCRIPCIÓN GENERAL:
          Orquesta el procesamiento completo de asistencia para todos los
          empleados activos que tengan un horario vigente en la fecha
          especificada.

      OBJETIVO:
          Ejecutar en orden todas las etapas necesarias para construir y
          consolidar el registro diario de asistencia en
          HR.tbl_AttendanceCalculations.

      FUNCIONALIDAD:
          1. Identifica los empleados activos con horario vigente en la fecha.
          2. Ejecuta el cálculo base de asistencia por empleado.
          3. Aplica novedades administrativas como permisos y vacaciones.
          4. Aplica justificaciones aprobadas que afecten atrasos o ausencias.
          5. Aplica recuperaciones de tiempo aprobadas.
          6. Procesa planificación de horas extra o recuperación.
          7. Finaliza y normaliza el registro diario antes de dejarlo aprobado.

      DETALLE DE CADA ETAPA:
          1. Base
             Ejecuta HR.sp_ProcessAttendanceBaseDay.
             Calcula la asistencia base del día usando:
               - horario asignado
               - marcaciones de entrada/salida
               - minutos trabajados
               - atraso bruto y neto
               - ausencia
               - salida anticipada
               - minutos nocturnos
               - minutos en feriado
             Además guarda el snapshot del horario aplicado.

          2. Leaves
             Ejecuta HR.sp_ProcessAttendanceLeavesDay.
             Aplica al consolidado diario las novedades de:
               - permisos
               - vacaciones
               - licencias médicas
               - minutos que descuentan vacaciones
             También actualiza las banderas relacionadas.

          3. Justifications
             Ejecuta HR.sp_ProcessAttendanceJustificationsDay.
             Aplica las justificaciones aprobadas del empleado para:
               - cubrir tardanzas
               - reducir ausencias
               - registrar minutos justificados
               - marcar que la justificación fue aplicada

          4. Recovery
             Ejecuta HR.sp_ProcessAttendanceRecoveryDay.
             Aplica los minutos recuperados aprobados del empleado en la fecha
             y ajusta la ausencia cuando corresponda.

          5. Planning
             Ejecuta HR.sp_ProcessAttendancePlanningDay.
             Procesa la planificación aprobada del empleado para:
               - horas extra planificadas
               - recuperación planificada
               - ejecución real sobre el día trabajado

          6. Finalize
             Ejecuta HR.sp_ProcessAttendanceFinalizeDay.
             Realiza validaciones y ajustes finales del registro, por ejemplo:
               - normalización de valores
               - recalculo final de subsidio
               - actualización de estado
               - sellado de metadatos del cálculo

      CONSIDERACIONES:
          - Este procedimiento no calcula directamente la lógica de negocio
            detallada, sino que coordina procedimientos especializados.
          - Si ocurre un error en cualquier empleado, se detiene la ejecución
            y se devuelve el detalle del empleado y la fecha procesada.
          - Está diseñado para ser llamado por procesos de reproceso diario o
            por el orquestador de rango.
    **********************************************************************/

    IF @WorkDate IS NULL
        THROW 50001, 'El parametro @WorkDate es obligatorio.', 1;

    /* =========================================================
       1) PARÁMETROS DEL SISTEMA: UNA SOLA VEZ POR FECHA
       ========================================================= */
    DECLARE
        @GraceMin INT = 0,
        @OTMin INT = 0,
        @NightStart TIME = NULL,
        @NightEnd TIME = NULL,
        @IsHoliday BIT = 0,
        @IsWeekend BIT = 0;

    SELECT
        @GraceMin = ISNULL(MAX(CASE WHEN name = 'TARDINESS_GRACE_MIN'
                                    THEN TRY_CAST(Pvalues AS INT) END), 0),
        @OTMin = ISNULL(MAX(CASE WHEN name = 'OT_MIN_THRESHOLD_MIN'
                                 THEN TRY_CAST(Pvalues AS INT) END), 0),
        @NightStart = MAX(CASE WHEN name = 'NIGHT_START'
                               THEN TRY_CAST(Pvalues AS TIME) END),
        @NightEnd = MAX(CASE WHEN name = 'NIGHT_END'
                             THEN TRY_CAST(Pvalues AS TIME) END)
    FROM HR.tbl_Parameters
    WHERE name IN
    (
        'TARDINESS_GRACE_MIN',
        'OT_MIN_THRESHOLD_MIN',
        'NIGHT_START',
        'NIGHT_END'
    );

    IF @NightStart IS NULL SET @NightStart = TRY_CAST('22:00:00' AS TIME);
    IF @NightEnd   IS NULL SET @NightEnd   = TRY_CAST('06:00:00' AS TIME);

    /* =========================================================
       2) CALENDARIO DEL DÍA: UNA SOLA VEZ POR FECHA
       ========================================================= */
    SELECT
        @IsHoliday = ISNULL(IsHoliday, 0),
        @IsWeekend = ISNULL(IsWeekend, 0)
    FROM HR.vw_Calendar
    WHERE D = @WorkDate;

    /* =========================================================
       3) EMPLEADOS A PROCESAR + CONTRACT TYPE + HORARIO VIGENTE
          Excluye empleados con GuardShiftPlanning activo en la fecha
          (esos se procesan en sp_ProcessGuardAttendanceDate).
       ========================================================= */
    DROP TABLE IF EXISTS #EmployeesToProcess;

    ;WITH CurrentSchedule AS
    (
        SELECT
            es.EmployeeID,
            es.ScheduleID,
            es.EmployeeSpecialScheduleId,
            -- 2026-09-09: ScheduleID puede ser NULL cuando el empleado tiene
            -- horario especial (ver tbl_EmployeeSpecialSchedules); COALESCE
            -- resuelve el horario efectivo desde cualquiera de las 2 fuentes.
            COALESCE(s.EntryTime, ss.EntryTime) AS EntryTime,
            COALESCE(s.ExitTime, ss.ExitTime) AS ExitTime,
            COALESCE(s.HasLunchBreak, ss.HasLunchBreak) AS HasLunchBreak,
            COALESCE(s.LunchStart, ss.LunchStart) AS LunchStart,
            COALESCE(s.LunchEnd, ss.LunchEnd) AS LunchEnd,
            ROW_NUMBER() OVER (
                PARTITION BY es.EmployeeID
                ORDER BY es.ValidFrom DESC, es.EmpScheduleID DESC
            ) AS rn
        FROM HR.tbl_EmployeeSchedules es
        LEFT JOIN HR.tbl_Schedules s
            ON s.ScheduleID = es.ScheduleID
        LEFT JOIN HR.tbl_EmployeeSpecialSchedules ss
            ON ss.EmployeeSpecialScheduleId = es.EmployeeSpecialScheduleId
        WHERE es.ValidFrom <= @WorkDate
          AND (es.ValidTo IS NULL OR es.ValidTo >= @WorkDate)
    )
    SELECT
        e.EmployeeID,
        ved.ContractType,
        cs.ScheduleID,
        cs.EmployeeSpecialScheduleId,
        cs.EntryTime,
        cs.ExitTime,
        cs.HasLunchBreak,
        cs.LunchStart,
        cs.LunchEnd,
        ROW_NUMBER() OVER (ORDER BY e.EmployeeID) AS RowNum
    INTO #EmployeesToProcess
    FROM HR.tbl_Employees e
    INNER JOIN CurrentSchedule cs
        ON cs.EmployeeID = e.EmployeeID
       AND cs.rn = 1
    LEFT JOIN HR.vw_EmployeeDetails ved
        ON ved.EmployeeID = e.EmployeeID
    -- 2026-10-06: antes filtraba e.IsActive = 1, lo que excluia del reproceso
    -- historico a empleados ya inactivos hoy pero que SI laboraban en @WorkDate
    -- (ej. backfill de picadas de alguien que ya salio). El estado vigente a la
    -- fecha procesada lo da HireDate + el horario (CurrentSchedule.ValidFrom/
    -- ValidTo ya filtrado arriba), no el flag de actividad actual.
    WHERE e.HireDate <= @WorkDate
      AND e.IsDeleted = 0
      AND (@FilterEmployeeID IS NULL OR e.EmployeeID = @FilterEmployeeID)
      AND NOT EXISTS (
          SELECT 1
          FROM HR.tbl_GuardShiftPlanning gsp
          WHERE gsp.EmployeeId          = e.EmployeeID
            AND gsp.WorkDate            = @WorkDate
            AND gsp.IsActiveForAssignment = 1
      );

    DECLARE
        @MaxRow INT,
        @RowNum INT = 1,
        @EmployeeID INT,
        @ContractType NVARCHAR(100),
        @ScheduleID INT,
        @EmployeeSpecialScheduleId INT,
        @EntryTime TIME,
        @ExitTime TIME,
        @HasLunch BIT,
        @LunchStartT TIME,
        @LunchEndT TIME;

    SELECT @MaxRow = MAX(RowNum)
    FROM #EmployeesToProcess;

    IF @MaxRow IS NULL
        SET @MaxRow = 0;

    WHILE @RowNum <= @MaxRow
    BEGIN
        SELECT
            @EmployeeID = EmployeeID,
            @ContractType = ContractType,
            @ScheduleID = ScheduleID,
            @EmployeeSpecialScheduleId = EmployeeSpecialScheduleId,
            @EntryTime = EntryTime,
            @ExitTime = ExitTime,
            @HasLunch = HasLunchBreak,
            @LunchStartT = LunchStart,
            @LunchEndT = LunchEnd
        FROM #EmployeesToProcess
        WHERE RowNum = @RowNum;

        BEGIN TRY
            EXEC HR.sp_ProcessAttendanceBaseDay
                 @EmployeeID   = @EmployeeID,
                 @WorkDate     = @WorkDate,
                 @GraceMin     = @GraceMin,
                 @OTMin        = @OTMin,
                 @NightStart   = @NightStart,
                 @NightEnd     = @NightEnd,
                 @ContractType = @ContractType,
                 @IsHoliday    = @IsHoliday,
                 @IsWeekend    = @IsWeekend,
                 @ScheduleID   = @ScheduleID,
                 @EntryTime    = @EntryTime,
                 @ExitTime     = @ExitTime,
                 @HasLunch     = @HasLunch,
                 @LunchStartT  = @LunchStartT,
                 @LunchEndT    = @LunchEndT,
                 @EmployeeSpecialScheduleId = @EmployeeSpecialScheduleId,
                 @SuppressRequiredOnNonWorkday = 1;

            EXEC HR.sp_ProcessAttendanceLeavesDay
                 @EmployeeID = @EmployeeID,
                 @WorkDate   = @WorkDate;

            EXEC HR.sp_ProcessAttendanceJustificationsDay
                 @EmployeeID = @EmployeeID,
                 @WorkDate   = @WorkDate;

            EXEC HR.sp_ProcessAttendanceRecoveryDay
                 @EmployeeID = @EmployeeID,
                 @WorkDate   = @WorkDate;

            -- 2026-09-09: antes NUNCA se pasaba @OverrideEntryTime/@OverrideExitTime
            -- para empleados normales (solo para guardias) — sp_ProcessTimePlanningForEmployeeDay
            -- reresolvía el horario internamente desde tbl_EmployeeSchedules, lo cual
            -- fallaba en silencio (horas extra en 0) para empleados con horario especial,
            -- ya que su ScheduleID es NULL. Pasar siempre el horario ya resuelto lo corrige
            -- para todos los casos sin cambiar el resultado de los que sí tenían catálogo.
            EXEC HR.sp_ProcessAttendancePlanningDay
                 @EmployeeID        = @EmployeeID,
                 @WorkDate          = @WorkDate,
                 @Debug             = @Debug,
                 @OverrideEntryTime = @EntryTime,
                 @OverrideExitTime  = @ExitTime;

            EXEC HR.sp_ProcessAttendanceFinalizeDay
                 @EmployeeID   = @EmployeeID,
                 @WorkDate     = @WorkDate,
                 @ContractType = @ContractType;
        END TRY
        BEGIN CATCH
            DECLARE @ErrMsg NVARCHAR(4000);
            DECLARE @ThrowMsg NVARCHAR(4000);

            SET @ErrMsg = ERROR_MESSAGE();

            SET @ThrowMsg =
                'Error procesando EmployeeID='
                + CAST(ISNULL(@EmployeeID, 0) AS VARCHAR(20))
                + ' Fecha='
                + CONVERT(VARCHAR(10), @WorkDate, 120)
                + ' -> '
                + ISNULL(@ErrMsg, 'Error no determinado.');

            THROW 50010, @ThrowMsg, 1;
        END CATCH;

        SET @RowNum += 1;
    END;

    DROP TABLE IF EXISTS #EmployeesToProcess;

    /* =========================================================
       4) GUARDIAS: procesamiento con horario rotativo
          Se ejecuta al final para que los SPs de novedades
          (permisos, vacaciones, justificaciones) ya estén
          completamente estabilizados en la fecha.
       ========================================================= */
    EXEC HR.sp_ProcessGuardAttendanceDate
         @WorkDate         = @WorkDate,
         @Debug            = @Debug,
         @FilterEmployeeID = @FilterEmployeeID;

    -- Estado automático de las planificaciones (horas extra / recuperación); nunca debe romper el cruce.
    BEGIN TRY
        EXEC HR.sp_RefreshTimePlanningStatuses;
    END TRY
    BEGIN CATCH
        PRINT 'sp_RefreshTimePlanningStatuses falló: ' + ERROR_MESSAGE();
    END CATCH;
END;

GO

-- [sp_ProcessAttendanceRecoveryDay]

/*------ HR.sp_ProcessAttendanceRecoveryDay---------*/
CREATE OR ALTER   PROCEDURE HR.sp_ProcessAttendanceRecoveryDay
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
      PROCEDIMIENTO: HR.sp_ProcessAttendanceRecoveryDay
      DESCRIPCIÓN:
          Aplica minutos recuperados aprobados al consolidado diario.

      RESPONSABILIDADES:
          - Consolidar minutos recuperados desde logs
          - Ajustar ausencia si la regla lo permite
    **********************************************************************/

    DECLARE
        @RecoveredMinutes INT = 0,
        @AbsentMinutes INT = 0;

    SELECT
        @RecoveredMinutes = ISNULL(SUM(trl.MinutesRecovered), 0)
    FROM HR.tbl_TimeRecoveryPlans trp
    INNER JOIN HR.tbl_TimeRecoveryLogs trl
        ON trl.RecoveryPlanID = trp.RecoveryPlanID
    WHERE trp.EmployeeID = @EmployeeID
      AND trl.ExecutedDate = @WorkDate;

    SELECT
        @AbsentMinutes = AbsentMinutes
    FROM HR.tbl_AttendanceCalculations
    WHERE EmployeeID = @EmployeeID
      AND WorkDate = @WorkDate
      AND JourneyNumber = @JourneyNumber;

    IF @RecoveredMinutes < 0 SET @RecoveredMinutes = 0;
    IF @AbsentMinutes IS NULL SET @AbsentMinutes = 0;

    UPDATE HR.tbl_AttendanceCalculations
    SET
        RecoveredMinutes = @RecoveredMinutes,
        AbsentMinutes = CASE
                            WHEN @RecoveredMinutes >= @AbsentMinutes THEN 0
                            ELSE @AbsentMinutes - @RecoveredMinutes
                        END,
        UpdatedAt = GETDATE()
    WHERE EmployeeID = @EmployeeID
      AND WorkDate = @WorkDate
      AND JourneyNumber = @JourneyNumber;
END;


GO
