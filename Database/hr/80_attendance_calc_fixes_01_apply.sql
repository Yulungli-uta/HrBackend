/* =====================================================================
   80_attendance_calc_fixes_01_apply.sql
   Correcciones del cálculo de asistencia (verificadas con datos reales el 2026-12-01). NO deja respaldo en la BD: las definiciones originales
   están en 80_attendance_calc_fixes_originals.sql (reversión = ejecutar ese archivo).
     A) HR.sp_ProcessAttendanceBaseDay — con partición mañana/tarde, un fin de semana o feriado sin turno real planificado seguía generando
        AUSENCIA aunque RequiredMinutes = 0 (la regla del 2026-09-22 solo anulaba el requerido total, no el de cada jornada). 10 filas en 30 días.
     B) HR.sp_ProcessAttendanceRunDate — (1) un empleado INACTIVO solo se procesa en las fechas en que aún trabajaba (tiene alguna picada ese día
        o posterior): antes seguía generando ausencias cada día después de salir (28 empleados, 532 filas en 30 días, horarios vigentes hasta 9999-12-31);
        (2) el error de un empleado ya no detiene el día de TODOS: se registra, se procesa al resto y al final se lanza un error resumen
        (el trabajo programado sigue marcando el fallo).
     C) HR.sp_ProcessAttendanceRecoveryDay — la recuperación se aplicaba a CADA jornada del día (guardias con doble turno la descontaban dos veces):
        ahora solo a la jornada 1, igual que las justificaciones.
   Verificación dentro de una transacción que se revierte: (1) NO REGRESIÓN: reprocesar días reales de empleados activos da el mismo resultado con las
   definiciones originales y las nuevas; (2) las 10 filas con ausencia sin requerido quedan en 0; (3) un inactivo no genera fila después de su última
   picada y sí antes; (4) el aislamiento de errores se prueba en una copia temporal con stubs (no toca datos) que se elimina siempre.
   Uso (sqlcmd -I):  -v Commit=0 simula y revierte;  -v Commit=1 aplica.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50800, 'Commit debe ser 0 o 1.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceRunDate')) LIKE N'%@Failed%' THROW 50801, 'Las correcciones del cálculo ya fueron aplicadas.', 1;

DECLARE @defBase NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceBaseDay'));
DECLARE @defRun  NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceRunDate'));
DECLARE @defRec  NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceRecoveryDay'));
IF @defBase IS NULL OR @defRun IS NULL OR @defRec IS NULL THROW 50802, 'No se pudo leer la definición de algún procedimiento.', 1;

DECLARE @lock INT;
EXEC @lock = sp_getapplock @Resource = N'HR_AttendanceProcessing', @LockMode = 'Exclusive', @LockOwner = 'Session', @LockTimeout = 120000;
IF @lock < 0 THROW 50803, 'No se obtuvo el candado de asistencia: hay un proceso en curso. Reintente en unos minutos.', 1;

BEGIN TRY
    DECLARE @nl NCHAR(1) = NCHAR(10);
    DECLARE @nBase NVARCHAR(MAX) = REPLACE(@defBase, NCHAR(13) + NCHAR(10), @nl);
    DECLARE @nRun  NVARCHAR(MAX) = REPLACE(@defRun,  NCHAR(13) + NCHAR(10), @nl);
    DECLARE @nRec  NVARCHAR(MAX) = REPLACE(@defRec,  NCHAR(13) + NCHAR(10), @nl);

    -- ---------- patrones exactos (cada uno debe aparecer UNA vez) ----------
    DECLARE @pBase NVARCHAR(400) = N'IF @RequiredAfternoonMin < 0 SET @RequiredAfternoonMin = 0;' + @nl + N'    END;';
    DECLARE @pRun1 NVARCHAR(400) = N'      AND e.IsDeleted = 0' + @nl + N'      AND (@FilterEmployeeID IS NULL OR e.EmployeeID = @FilterEmployeeID)' + @nl + N'      AND NOT EXISTS (';
    DECLARE @pRun2 NVARCHAR(400) = N'    DECLARE' + @nl + N'        @MaxRow INT,';
    DECLARE @pRun3 NVARCHAR(400) = N'            THROW 50010, @ThrowMsg, 1;' + @nl + N'        END CATCH;';
    DECLARE @pRun4 NVARCHAR(400) = N'    END CATCH;' + @nl + N'END;';
    DECLARE @pRec  NVARCHAR(400) = N'    IF @RecoveredMinutes < 0 SET @RecoveredMinutes = 0;';

    DECLARE @cBase INT = (LEN(@nBase + N'x') - LEN(REPLACE(@nBase, @pBase, N'') + N'x')) / LEN(@pBase);
    DECLARE @cRun1 INT = (LEN(@nRun  + N'x') - LEN(REPLACE(@nRun,  @pRun1, N'') + N'x')) / LEN(@pRun1);
    DECLARE @cRun2 INT = (LEN(@nRun  + N'x') - LEN(REPLACE(@nRun,  @pRun2, N'') + N'x')) / LEN(@pRun2);
    DECLARE @cRun3 INT = (LEN(@nRun  + N'x') - LEN(REPLACE(@nRun,  @pRun3, N'') + N'x')) / LEN(@pRun3);
    DECLARE @cRun4 INT = (LEN(@nRun  + N'x') - LEN(REPLACE(@nRun,  @pRun4, N'') + N'x')) / LEN(@pRun4);
    DECLARE @cRec  INT = (LEN(@nRec  + N'x') - LEN(REPLACE(@nRec,  @pRec,  N'') + N'x')) / LEN(@pRec);
    IF @cBase <> 1 OR @cRun1 <> 1 OR @cRun2 <> 1 OR @cRun3 <> 1 OR @cRun4 <> 1 OR @cRec <> 1
        THROW 50804, 'El texto de algún procedimiento no coincide con lo esperado (la definición cambió): no se aplica nada.', 1;

    -- ---------- textos nuevos ----------
    DECLARE @newBase NVARCHAR(MAX) = REPLACE(@nBase, @pBase,
        N'IF @RequiredAfternoonMin < 0 SET @RequiredAfternoonMin = 0;' + @nl + N'    END;' + @nl + @nl
      + N'    -- 2026-12-01: en fin de semana/feriado sin turno real planificado tampoco se exige ninguna jornada (mañana/tarde): antes la ausencia' + @nl
      + N'    -- se calculaba por jornada aunque RequiredMinutes ya estuviera en 0 (ausencia con 0 requeridos en días no laborables trabajados).' + @nl
      + N'    IF (@SuppressRequiredOnNonWorkday = 1 AND (@IsWeekend = 1 OR @IsHoliday = 1))' + @nl
      + N'    BEGIN' + @nl
      + N'        SET @RequiredMorningMin   = 0;' + @nl
      + N'        SET @RequiredAfternoonMin = 0;' + @nl
      + N'    END;');

    DECLARE @newRun NVARCHAR(MAX) = @nRun;
    SET @newRun = REPLACE(@newRun, @pRun1,
        N'      AND e.IsDeleted = 0' + @nl
      + N'      -- 2026-12-01: un empleado INACTIVO solo se procesa en las fechas en que aún trabajaba (tiene alguna picada ese día o posterior).' + @nl
      + N'      -- Antes seguía generando ausencias cada día después de salir (su horario vigente llega hasta 9999-12-31). Los activos no cambian.' + @nl
      + N'      AND (e.IsActive = 1 OR EXISTS (SELECT 1 FROM HR.tbl_AttendancePunches pu WHERE pu.EmployeeID = e.EmployeeID AND pu.PunchTime >= CAST(@WorkDate AS DATETIME2)))' + @nl
      + N'      AND (@FilterEmployeeID IS NULL OR e.EmployeeID = @FilterEmployeeID)' + @nl
      + N'      AND NOT EXISTS (');
    SET @newRun = REPLACE(@newRun, @pRun2,
        N'    -- 2026-12-01: fallos por empleado (se registran y se continúa; al final se lanza un error resumen).' + @nl
      + N'    DECLARE @Failed TABLE (EmployeeID INT, Message NVARCHAR(1000));' + @nl + @nl
      + N'    DECLARE' + @nl + N'        @MaxRow INT,');
    SET @newRun = REPLACE(@newRun, @pRun3,
        N'            -- 2026-12-01: el error de un empleado ya no detiene el día de todos. Si hay una transacción externa condenada (XACT_STATE = -1)' + @nl
      + N'            -- no se puede continuar y se conserva el comportamiento anterior (lanzar).' + @nl
      + N'            IF XACT_STATE() = -1 THROW 50010, @ThrowMsg, 1;' + @nl + @nl
      + N'            INSERT @Failed (EmployeeID, Message) VALUES (@EmployeeID, LEFT(@ThrowMsg, 1000));' + @nl
      + N'        END CATCH;');
    SET @newRun = REPLACE(@newRun, @pRun4,
        N'    END CATCH;' + @nl + @nl
      + N'    -- 2026-12-01: el resto de empleados ya se procesó; se informa el fallo para que el trabajo quede marcado con error.' + @nl
      + N'    IF EXISTS (SELECT 1 FROM @Failed)' + @nl
      + N'    BEGIN' + @nl
      + N'        DECLARE @FailCount INT = (SELECT COUNT(*) FROM @Failed);' + @nl
      + N'        DECLARE @FailList NVARCHAR(1500) = (SELECT STRING_AGG(m, N'' | '') FROM (SELECT TOP (4) LEFT(Message, 350) AS m FROM @Failed ORDER BY EmployeeID) x);' + @nl
      + N'        DECLARE @FailMsg NVARCHAR(2000) = LEFT(CONCAT(N''Fallaron '', @FailCount, N'' empleado(s) el '', CONVERT(VARCHAR(10), @WorkDate, 120), N'' (el resto se procesó): '', @FailList), 2000);' + @nl
      + N'        THROW 50011, @FailMsg, 1;' + @nl
      + N'    END;' + @nl
      + N'END;');

    DECLARE @newRec NVARCHAR(MAX) = REPLACE(@nRec, @pRec,
        N'    IF @RecoveredMinutes < 0 SET @RecoveredMinutes = 0;' + @nl
      + N'    -- 2026-12-01: la recuperación se aplica solo a la jornada 1 (guardias con doble turno la descontaban en cada jornada).' + @nl
      + N'    IF @JourneyNumber <> 1 SET @RecoveredMinutes = 0;');

    DECLARE @sqlBase NVARCHAR(MAX) = STUFF(@newBase, CHARINDEX(N'CREATE', @newBase), 6, N'ALTER');
    DECLARE @sqlRun  NVARCHAR(MAX) = STUFF(@newRun,  CHARINDEX(N'CREATE', @newRun),  6, N'ALTER');
    DECLARE @sqlRec  NVARCHAR(MAX) = STUFF(@newRec,  CHARINDEX(N'CREATE', @newRec),  6, N'ALTER');

    DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(170), ok BIT, detalle NVARCHAR(200));

    /* ============ PRUEBA 4: aislamiento de errores en una COPIA temporal con stubs (no toca datos; se elimina siempre) ============ */
    CREATE TABLE #zz_processed (EmployeeID INT);
    DECLARE @t4err INT = NULL, @t4msg NVARCHAR(2000) = NULL;
    BEGIN TRY
        EXEC (N'CREATE PROCEDURE HR.zz_stub_noop @EmployeeID INT = NULL, @WorkDate DATE = NULL, @Debug BIT = 0, @OverrideEntryTime TIME = NULL, @OverrideExitTime TIME = NULL, @ContractType NVARCHAR(100) = NULL, @FilterEmployeeID INT = NULL AS BEGIN SET NOCOUNT ON; END');
        EXEC (N'CREATE PROCEDURE HR.zz_stub_base @EmployeeID INT, @WorkDate DATE, @GraceMin INT = NULL, @OTMin INT = NULL, @NightStart TIME = NULL, @NightEnd TIME = NULL, @ContractType NVARCHAR(100) = NULL, @IsHoliday BIT = 0, @IsWeekend BIT = 0, @ScheduleID INT = NULL, @EntryTime TIME = NULL, @ExitTime TIME = NULL, @HasLunch BIT = NULL, @LunchStartT TIME = NULL, @LunchEndT TIME = NULL, @EmployeeSpecialScheduleId INT = NULL, @SuppressRequiredOnNonWorkday BIT = 0 AS BEGIN SET NOCOUNT ON; IF @EmployeeID % 7 = 0 THROW 50099, N''fallo simulado'', 1; INSERT #zz_processed (EmployeeID) VALUES (@EmployeeID); END');
        DECLARE @copy NVARCHAR(MAX) = @newRun;
        SET @copy = REPLACE(@copy, N'HR.sp_ProcessAttendanceRunDate', N'HR.zz_rundate_test');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessAttendanceBaseDay', N'EXEC HR.zz_stub_base');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessAttendanceLeavesDay', N'EXEC HR.zz_stub_noop');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessAttendanceJustificationsDay', N'EXEC HR.zz_stub_noop');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessAttendanceRecoveryDay', N'EXEC HR.zz_stub_noop');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessAttendancePlanningDay', N'EXEC HR.zz_stub_noop');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessAttendanceFinalizeDay', N'EXEC HR.zz_stub_noop');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_ProcessGuardAttendanceDate', N'EXEC HR.zz_stub_noop');
        SET @copy = REPLACE(@copy, N'EXEC HR.sp_RefreshTimePlanningStatuses', N'EXEC HR.zz_stub_noop');
        EXEC (@copy);
        BEGIN TRY
            EXEC HR.zz_rundate_test @WorkDate = '2026-11-25';
        END TRY
        BEGIN CATCH
            SET @t4err = ERROR_NUMBER(); SET @t4msg = ERROR_MESSAGE();
        END CATCH;
    END TRY
    BEGIN CATCH
        SET @t4msg = N'ERROR EN LA PRUEBA: ' + ERROR_MESSAGE();
    END CATCH;
    IF OBJECT_ID(N'HR.zz_rundate_test', N'P') IS NOT NULL DROP PROCEDURE HR.zz_rundate_test;
    IF OBJECT_ID(N'HR.zz_stub_base', N'P') IS NOT NULL DROP PROCEDURE HR.zz_stub_base;
    IF OBJECT_ID(N'HR.zz_stub_noop', N'P') IS NOT NULL DROP PROCEDURE HR.zz_stub_noop;
    DECLARE @t4done INT = (SELECT COUNT(*) FROM #zz_processed), @t4max INT = (SELECT MAX(EmployeeID) FROM #zz_processed);
    DROP TABLE #zz_processed;
    INSERT @checks (prueba, ok, detalle) VALUES
     (N'Aislamiento: el error de un empleado NO detiene al resto del día', IIF(@t4done > 20 AND @t4max > 100, 1, 0), CONCAT(@t4done, N' empleados procesados, mayor ID ', @t4max)),
     (N'Aislamiento: al final se lanza el error resumen (50011)',          IIF(@t4err = 50011 AND @t4msg LIKE N'Fallaron %', 1, 0), LEFT(ISNULL(@t4msg, N'(sin error)'), 120)),
     (N'Prueba temporal eliminada (sin objetos zz_ en la BD)',               IIF(OBJECT_ID(N'HR.zz_rundate_test') IS NULL AND OBJECT_ID(N'HR.zz_stub_base') IS NULL AND OBJECT_ID(N'HR.zz_stub_noop') IS NULL, 1, 0), N'');

    /* ============ TRANSACCIÓN DE PRUEBAS (se revierte) ============ */
    BEGIN TRAN;

    DECLARE @pairs TABLE (EmployeeID INT, WorkDate DATE);
    INSERT @pairs (EmployeeID, WorkDate)
    SELECT TOP (14) c.EmployeeID, c.WorkDate FROM HR.tbl_AttendanceCalculations c JOIN HR.tbl_Employees e ON e.EmployeeID = c.EmployeeID
    WHERE c.WorkDate >= DATEADD(day, -20, CAST(SYSDATETIME() AS date)) AND c.WorkDate < CAST(SYSDATETIME() AS date) AND c.RequiredMinutes > 0 AND e.IsActive = 1 AND c.JourneyNumber = 1
    ORDER BY NEWID();
    DECLARE @pairCount INT = (SELECT COUNT(*) FROM @pairs);

    DECLARE @bugs TABLE (EmployeeID INT, WorkDate DATE);
    INSERT @bugs (EmployeeID, WorkDate)
    SELECT TOP (12) EmployeeID, WorkDate FROM HR.tbl_AttendanceCalculations
    WHERE WorkDate >= DATEADD(day, -30, CAST(SYSDATETIME() AS date)) AND WorkDate < CAST(SYSDATETIME() AS date) AND AbsentMinutes > RequiredMinutes AND RequiredMinutes = 0
    ORDER BY WorkDate DESC;
    DECLARE @bugCount INT = (SELECT COUNT(*) FROM @bugs);
    DECLARE @bugBefore INT = (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations c JOIN @bugs b ON b.EmployeeID = c.EmployeeID AND b.WorkDate = c.WorkDate WHERE c.AbsentMinutes > c.RequiredMinutes);

    DECLARE @chk1 INT, @chk2 INT, @e INT, @d DATE;

    -- (1) reproceso con las definiciones ORIGINALES (se revierte)
    SAVE TRANSACTION t_base;
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT EmployeeID, WorkDate FROM @pairs;
    OPEN cur; FETCH NEXT FROM cur INTO @e, @d;
    WHILE @@FETCH_STATUS = 0 BEGIN EXEC HR.sp_ProcessAttendanceRunRange @FromDate = @d, @ToDate = @d, @Debug = 0, @FilterEmployeeID = @e; FETCH NEXT FROM cur INTO @e, @d; END
    CLOSE cur; DEALLOCATE cur;
    SELECT @chk1 = CHECKSUM_AGG(BINARY_CHECKSUM(c.AbsentMinutes, c.MinutesLate, c.TardinessMin, c.EarlyLeaveMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MedicalLeaveMinutes,
            c.PaidLeaveMinutes, c.UnpaidLeaveMinutes, c.VacationDeductedMinutes, c.RecoveredMinutes, c.OvertimeMinutes, c.NightMinutes, c.HolidayMinutes, c.RecoveryExecutedMinutes,
            c.TotalWorkedMinutes, c.RegularMinutes, c.RequiredMinutes, c.HasPermission, c.HasVacation, c.HasMedicalLeave, c.FoodSubsidy))
    FROM HR.tbl_AttendanceCalculations c JOIN @pairs p ON p.EmployeeID = c.EmployeeID AND p.WorkDate = c.WorkDate;
    ROLLBACK TRANSACTION t_base;

    -- (2) aplicar las definiciones nuevas
    EXEC sp_executesql @sqlBase;
    EXEC sp_executesql @sqlRun;
    EXEC sp_executesql @sqlRec;

    -- (3) mismo reproceso con las definiciones NUEVAS (se revierte): debe dar lo mismo en empleados activos con día laborable
    SAVE TRANSACTION t_new;
    DECLARE cur2 CURSOR LOCAL FAST_FORWARD FOR SELECT EmployeeID, WorkDate FROM @pairs;
    OPEN cur2; FETCH NEXT FROM cur2 INTO @e, @d;
    WHILE @@FETCH_STATUS = 0 BEGIN EXEC HR.sp_ProcessAttendanceRunRange @FromDate = @d, @ToDate = @d, @Debug = 0, @FilterEmployeeID = @e; FETCH NEXT FROM cur2 INTO @e, @d; END
    CLOSE cur2; DEALLOCATE cur2;
    SELECT @chk2 = CHECKSUM_AGG(BINARY_CHECKSUM(c.AbsentMinutes, c.MinutesLate, c.TardinessMin, c.EarlyLeaveMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MedicalLeaveMinutes,
            c.PaidLeaveMinutes, c.UnpaidLeaveMinutes, c.VacationDeductedMinutes, c.RecoveredMinutes, c.OvertimeMinutes, c.NightMinutes, c.HolidayMinutes, c.RecoveryExecutedMinutes,
            c.TotalWorkedMinutes, c.RegularMinutes, c.RequiredMinutes, c.HasPermission, c.HasVacation, c.HasMedicalLeave, c.FoodSubsidy))
    FROM HR.tbl_AttendanceCalculations c JOIN @pairs p ON p.EmployeeID = c.EmployeeID AND p.WorkDate = c.WorkDate;
    ROLLBACK TRANSACTION t_new;

    -- (4) ausencia sin requerido: reprocesar las filas defectuosas con las definiciones nuevas
    DECLARE @bugAfter INT;
    SAVE TRANSACTION t_bug;
    DECLARE cur3 CURSOR LOCAL FAST_FORWARD FOR SELECT EmployeeID, WorkDate FROM @bugs;
    OPEN cur3; FETCH NEXT FROM cur3 INTO @e, @d;
    WHILE @@FETCH_STATUS = 0 BEGIN EXEC HR.sp_ProcessAttendanceRunRange @FromDate = @d, @ToDate = @d, @Debug = 0, @FilterEmployeeID = @e; FETCH NEXT FROM cur3 INTO @e, @d; END
    CLOSE cur3; DEALLOCATE cur3;
    SELECT @bugAfter = COUNT(*) FROM HR.tbl_AttendanceCalculations c JOIN @bugs b ON b.EmployeeID = c.EmployeeID AND b.WorkDate = c.WorkDate WHERE c.AbsentMinutes > c.RequiredMinutes;
    ROLLBACK TRANSACTION t_bug;

    -- (5) inactivo: sin fila después de su última picada; con fila en el día de su última picada
    DECLARE @ie INT = NULL, @lp DATETIME2 = NULL, @inactiveAfter INT = -1, @inactiveBefore INT = -1;
    SELECT TOP (1) @ie = e.EmployeeID, @lp = x.lp
    FROM HR.tbl_Employees e CROSS APPLY (SELECT MAX(p.PunchTime) lp FROM HR.tbl_AttendancePunches p WHERE p.EmployeeID = e.EmployeeID) x
    WHERE e.IsActive = 0 AND x.lp IS NOT NULL AND x.lp < '2026-11-01'
      AND EXISTS (SELECT 1 FROM HR.tbl_AttendanceCalculations c WHERE c.EmployeeID = e.EmployeeID AND c.WorkDate = '2026-11-30')
      AND EXISTS (SELECT 1 FROM HR.tbl_AttendanceCalculations c WHERE c.EmployeeID = e.EmployeeID AND c.WorkDate = CAST(x.lp AS date))
    ORDER BY e.EmployeeID;
    IF @ie IS NOT NULL
    BEGIN
        DECLARE @d0 DATE = CAST(@lp AS date);
        SAVE TRANSACTION t_inactive;
        DELETE FROM HR.tbl_AttendanceCalculations WHERE EmployeeID = @ie AND WorkDate = '2026-11-30';
        EXEC HR.sp_ProcessAttendanceRunRange @FromDate = '2026-11-30', @ToDate = '2026-11-30', @Debug = 0, @FilterEmployeeID = @ie;
        SELECT @inactiveAfter = COUNT(*) FROM HR.tbl_AttendanceCalculations WHERE EmployeeID = @ie AND WorkDate = '2026-11-30';
        DELETE FROM HR.tbl_AttendanceCalculations WHERE EmployeeID = @ie AND WorkDate = @d0;
        EXEC HR.sp_ProcessAttendanceRunRange @FromDate = @d0, @ToDate = @d0, @Debug = 0, @FilterEmployeeID = @ie;
        SELECT @inactiveBefore = COUNT(*) FROM HR.tbl_AttendanceCalculations WHERE EmployeeID = @ie AND WorkDate = @d0;
        ROLLBACK TRANSACTION t_inactive;
    END

    INSERT @checks (prueba, ok, detalle) VALUES
     (N'Casos de prueba reales para la no regresión',                                     IIF(@pairCount >= 8, 1, 0), CONCAT(@pairCount, N' empleado-día de empleados activos')),
     (N'NO REGRESIÓN: definiciones nuevas = originales (empleados activos, día laborable)', IIF(@chk1 = @chk2, 1, 0), CONCAT(N'checksum original ', @chk1, N' / nuevo ', @chk2)),
     (N'Ausencia sin requerido: filas defectuosas antes del cambio',                       IIF(@bugCount = 0 OR @bugBefore > 0, 1, 0), CONCAT(@bugBefore, N' de ', @bugCount, N' con ausencia > requerido')),
     (N'Ausencia sin requerido: después del cambio quedan 0',                              IIF(@bugAfter = 0, 1, 0), CONCAT(@bugAfter, N' filas')),
     (N'Inactivo: NO genera fila después de su última picada',                             IIF(@ie IS NULL OR @inactiveAfter = 0, 1, 0), IIF(@ie IS NULL, N'(sin caso de prueba)', CONCAT(N'empleado ', @ie, N': ', @inactiveAfter, N' fila(s) el 2026-11-30'))),
     (N'Inactivo: SÍ genera fila el día de su última picada (reproceso histórico)',        IIF(@ie IS NULL OR @inactiveBefore >= 1, 1, 0), IIF(@ie IS NULL, N'(sin caso de prueba)', CONCAT(@inactiveBefore, N' fila(s)'))),
     (N'Definiciones nuevas instaladas',                                                   IIF(OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceRunDate')) LIKE N'%@Failed%' AND OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceRunDate')) LIKE N'%pu.EmployeeID%'
                                                                                              AND OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceBaseDay')) LIKE N'%2026-12-01: en fin de semana%'
                                                                                              AND OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceRecoveryDay')) LIKE N'%@JourneyNumber <> 1%', 1, 0), N'');

    SELECT n, prueba, ok, detalle FROM @checks;
    IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50805, 'Una verificación falló: todo revertido.', 1; END

    IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
    ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    EXEC sp_releaseapplock @Resource = N'HR_AttendanceProcessing', @LockOwner = 'Session';
    THROW;
END CATCH
EXEC sp_releaseapplock @Resource = N'HR_AttendanceProcessing', @LockOwner = 'Session';
