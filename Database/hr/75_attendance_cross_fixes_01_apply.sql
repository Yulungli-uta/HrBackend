/* =====================================================================
   75_attendance_cross_fixes_01_apply.sql
   FASE 3 — Correcciones del cruce de picadas (3 cambios pequeños y verificados). NO deja respaldo en la BD (las originales están en 75_attendance_cross_fixes_originals.sql) y comprueba que
   reprocesar días reales con las definiciones nuevas da EXACTAMENTE el mismo resultado que con las originales (no regresión).
     A) Vacaciones borradas (IsDeleted = 1): el cruce y vw_LeaveWindows las seguían contando como licencia -> se excluyen.
        (HR.sp_ProcessAttendanceLeavesDay, HR.vw_LeaveWindows)
     B) Doble resta de licencia médica: MedicalLeaveMinutes es un SUBCONJUNTO de PermissionMinutes (las ventanas médicas ya están en los permisos)
        pero se restaba también aparte de AbsentMinutes -> un permiso médico por horas perdonaba el doble. Se resta solo Vacación + Permiso.
        (hoy ninguna fila de asistencia tiene minutos médicos: el cambio no altera datos existentes)
     C) Recuperación idempotente: HR.sp_ProcessTimePlanningForEmployeeDay descontaba RecoveryPendingMin en cada ejecución sin comprobar si ese día ya
        se había descontado (reprocesar = descontar dos veces). Ahora descuenta solo la DIFERENCIA contra RecoveryExecutedMinutes ya guardado
        (BaseDay no lo reinicia). Con valor previo 0 el comportamiento es idéntico al anterior. Hoy no hay ejecuciones de recuperación: sin datos reales
        para probarlo, el reproceso automático de días con recuperación sigue bloqueado hasta activar ATT_REPROCESS_ALLOW_RECOVERY.
   Además crea el parámetro ATT_REPROCESS_ALLOW_RECOVERY = OFF y toma el candado de asistencia durante el script.
   Uso (sqlcmd -I):  -v Commit=0  simula y revierte;  -v Commit=1  aplica. Aborta con THROW si alguna verificación falla.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50700, 'Commit debe ser 0 o 1.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'HR.vw_LeaveWindows')) LIKE N'%IsDeleted%' THROW 50701, 'Las correcciones del cruce ya fueron aplicadas.', 1;
IF EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name = N'ATT_REPROCESS_ALLOW_RECOVERY') THROW 50702, 'Ya existe ATT_REPROCESS_ALLOW_RECOVERY.', 1;

DECLARE @defLeaves NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceLeavesDay'));
DECLARE @defPlan   NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessTimePlanningForEmployeeDay'));
DECLARE @defView   NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'HR.vw_LeaveWindows'));
IF @defLeaves IS NULL OR @defPlan IS NULL OR @defView IS NULL THROW 50703, 'No se pudo leer la definición de algún objeto a corregir (permisos insuficientes o no existe).', 1;

-- Candado único de asistencia durante toda la prueba (el mismo que usa el backend)
DECLARE @lock INT;
EXEC @lock = sp_getapplock @Resource = N'HR_AttendanceProcessing', @LockMode = 'Exclusive', @LockOwner = 'Session', @LockTimeout = 120000;
IF @lock < 0 THROW 50704, 'No se obtuvo el candado de asistencia: hay un proceso de asistencia en curso. Reintente en unos minutos.', 1;

BEGIN TRY
BEGIN TRAN;

-- Las definiciones originales NO se respaldan en la BD: están en 75_attendance_cross_fixes_originals.sql

-- Casos de prueba reales: 5 empleado-día con permiso/vacación y 5 días comunes de los últimos 20 días
DECLARE @pairs TABLE (EmployeeID INT, WorkDate DATE);
INSERT @pairs (EmployeeID, WorkDate)
SELECT TOP (5) EmployeeID, WorkDate FROM HR.tbl_AttendanceCalculations
WHERE WorkDate >= DATEADD(day, -20, CAST(SYSDATETIME() AS date)) AND WorkDate < CAST(SYSDATETIME() AS date) AND (VacationMinutes > 0 OR PermissionMinutes > 0) ORDER BY NEWID();
INSERT @pairs (EmployeeID, WorkDate)
SELECT TOP (5) c.EmployeeID, c.WorkDate FROM HR.tbl_AttendanceCalculations c
WHERE c.WorkDate >= DATEADD(day, -20, CAST(SYSDATETIME() AS date)) AND c.WorkDate < CAST(SYSDATETIME() AS date) AND c.VacationMinutes = 0 AND c.PermissionMinutes = 0
  AND NOT EXISTS (SELECT 1 FROM @pairs p WHERE p.EmployeeID = c.EmployeeID AND p.WorkDate = c.WorkDate) ORDER BY NEWID();
DECLARE @pairCount INT = (SELECT COUNT(*) FROM @pairs);

DECLARE @chk0 INT, @chk1 INT, @chk2 INT, @e INT, @d DATE;
DECLARE @sumCols NVARCHAR(MAX) = N'';  -- (documentación) columnas comparadas: ver SELECT de checksum

-- (0) valores guardados hoy
SELECT @chk0 = CHECKSUM_AGG(BINARY_CHECKSUM(c.AbsentMinutes, c.MinutesLate, c.TardinessMin, c.EarlyLeaveMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MedicalLeaveMinutes,
        c.PaidLeaveMinutes, c.UnpaidLeaveMinutes, c.VacationDeductedMinutes, c.RecoveredMinutes, c.OvertimeMinutes, c.NightMinutes, c.HolidayMinutes, c.RecoveryExecutedMinutes,
        c.TotalWorkedMinutes, c.RegularMinutes, c.RequiredMinutes, c.HasPermission, c.HasVacation, c.HasMedicalLeave, c.FoodSubsidy))
FROM HR.tbl_AttendanceCalculations c JOIN @pairs p ON p.EmployeeID = c.EmployeeID AND p.WorkDate = c.WorkDate;

-- (1) reproceso con las definiciones ORIGINALES (se revierte)
SAVE TRANSACTION t_base;
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT EmployeeID, WorkDate FROM @pairs;
OPEN cur; FETCH NEXT FROM cur INTO @e, @d;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC HR.sp_ProcessAttendanceRunRange @FromDate = @d, @ToDate = @d, @Debug = 0, @FilterEmployeeID = @e;
    FETCH NEXT FROM cur INTO @e, @d;
END
CLOSE cur; DEALLOCATE cur;
SELECT @chk1 = CHECKSUM_AGG(BINARY_CHECKSUM(c.AbsentMinutes, c.MinutesLate, c.TardinessMin, c.EarlyLeaveMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MedicalLeaveMinutes,
        c.PaidLeaveMinutes, c.UnpaidLeaveMinutes, c.VacationDeductedMinutes, c.RecoveredMinutes, c.OvertimeMinutes, c.NightMinutes, c.HolidayMinutes, c.RecoveryExecutedMinutes,
        c.TotalWorkedMinutes, c.RegularMinutes, c.RequiredMinutes, c.HasPermission, c.HasVacation, c.HasMedicalLeave, c.FoodSubsidy))
FROM HR.tbl_AttendanceCalculations c JOIN @pairs p ON p.EmployeeID = c.EmployeeID AND p.WorkDate = c.WorkDate;
ROLLBACK TRANSACTION t_base;

-- (2) aplicar las correcciones, cada una con comprobación del número exacto de coincidencias
DECLARE @nl NCHAR(1) = NCHAR(10);
DECLARE @pLeavesA NVARCHAR(200) = N'AND v.Status IN (''Planned'', ''Approved'', ''InProgress'', ''Completed'')';
DECLARE @pLeavesB NVARCHAR(200) = N'(@VacationMinutes + @PermissionMinutes + @MedicalLeaveMinutes)';
DECLARE @pViewA   NVARCHAR(200) = N'FROM HR.tbl_Vacations v WHERE v.Status IN (''Planned'',''InProgress'')';
DECLARE @pPlan1   NVARCHAR(200) = N'-- 8) Actualizar tbl_AttendanceCalculations con minutos verificados';
DECLARE @pPlan2   NVARCHAR(200) = N'IF @TotalRecoveryMin > 0';
DECLARE @pPlan3   NVARCHAR(200) = N'RecoveryPendingMin - @TotalRecoveryMin';

DECLARE @newLeaves NVARCHAR(MAX) = REPLACE(@defLeaves, NCHAR(13) + NCHAR(10), @nl);
DECLARE @newPlan   NVARCHAR(MAX) = REPLACE(@defPlan,   NCHAR(13) + NCHAR(10), @nl);
DECLARE @newView   NVARCHAR(MAX) = REPLACE(@defView,   NCHAR(13) + NCHAR(10), @nl);

DECLARE @cLeavesA INT = (LEN(@newLeaves + N'x') - LEN(REPLACE(@newLeaves, @pLeavesA, N'') + N'x')) / LEN(@pLeavesA);
DECLARE @cLeavesB INT = (LEN(@newLeaves + N'x') - LEN(REPLACE(@newLeaves, @pLeavesB, N'') + N'x')) / LEN(@pLeavesB);
DECLARE @cViewA   INT = (LEN(@newView   + N'x') - LEN(REPLACE(@newView,   @pViewA,   N'') + N'x')) / LEN(@pViewA);
DECLARE @cPlan1   INT = (LEN(@newPlan   + N'x') - LEN(REPLACE(@newPlan,   @pPlan1,   N'') + N'x')) / LEN(@pPlan1);
DECLARE @cPlan2   INT = (LEN(@newPlan   + N'x') - LEN(REPLACE(@newPlan,   @pPlan2,   N'') + N'x')) / LEN(@pPlan2);
DECLARE @cPlan3   INT = (LEN(@newPlan   + N'x') - LEN(REPLACE(@newPlan,   @pPlan3,   N'') + N'x')) / LEN(@pPlan3);
IF @cLeavesA <> 1 OR @cLeavesB <> 2 OR @cViewA <> 1 OR @cPlan1 <> 1 OR @cPlan2 <> 1 OR @cPlan3 <> 2
    THROW 50705, 'El texto de algún procedimiento no coincide con lo esperado (la definición cambió): no se aplica nada.', 1;

SET @newLeaves = REPLACE(@newLeaves, @pLeavesA, N'AND v.IsDeleted = 0 -- 2026-11-30: una vacación borrada (borrado lógico) ya no cuenta como licencia' + @nl + N'          ' + @pLeavesA);
SET @newLeaves = REPLACE(@newLeaves, @pLeavesB, N'(@VacationMinutes + @PermissionMinutes)');   -- 2026-11-30: MedicalLeaveMinutes ya está incluido en PermissionMinutes (no se resta dos veces)
SET @newView   = REPLACE(@newView,   @pViewA,   N'FROM HR.tbl_Vacations v WHERE v.IsDeleted = 0 AND v.Status IN (''Planned'',''InProgress'')');
SET @newPlan   = REPLACE(@newPlan,   @pPlan1,   @pPlan1 + @nl + N'    -- 2026-11-30: se lee el valor previo de RecoveryExecutedMinutes: reprocesar un día NO debe descontar dos veces el saldo (se descuenta la diferencia)' + @nl
                                              + N'    DECLARE @PrevRecoveryMin INT = ISNULL((SELECT TOP 1 RecoveryExecutedMinutes FROM HR.tbl_AttendanceCalculations WHERE EmployeeID = @EmployeeID AND WorkDate = @WorkDate AND JourneyNumber = @JourneyNumber), 0);');
SET @newPlan   = REPLACE(@newPlan,   @pPlan2,   N'IF @TotalRecoveryMin <> @PrevRecoveryMin');
SET @newPlan   = REPLACE(@newPlan,   @pPlan3,   N'RecoveryPendingMin - (@TotalRecoveryMin - @PrevRecoveryMin)');

DECLARE @sqlLeaves NVARCHAR(MAX) = STUFF(@newLeaves, CHARINDEX(N'CREATE', @newLeaves), 6, N'ALTER');
DECLARE @sqlPlan   NVARCHAR(MAX) = STUFF(@newPlan,   CHARINDEX(N'CREATE', @newPlan),   6, N'ALTER');
DECLARE @sqlView   NVARCHAR(MAX) = STUFF(@newView,   CHARINDEX(N'CREATE', @newView),   6, N'ALTER');
EXEC sp_executesql @sqlView;
EXEC sp_executesql @sqlLeaves;
EXEC sp_executesql @sqlPlan;

INSERT HR.tbl_Parameters (name, Pvalues, Description, DataType, IsActive) VALUES
 (N'ATT_REPROCESS_ALLOW_RECOVERY', N'OFF', N'Reproceso de asistencia: ON permite reprocesar días con recuperación ya aplicada (solo tras verificar con datos reales que el descuento de saldo es por diferencia); OFF los deja en revisión manual', N'TEXTO', 1);

-- (3) mismo reproceso con las definiciones NUEVAS (se revierte): debe dar el mismo resultado que con las originales
SAVE TRANSACTION t_new;
DECLARE cur2 CURSOR LOCAL FAST_FORWARD FOR SELECT EmployeeID, WorkDate FROM @pairs;
OPEN cur2; FETCH NEXT FROM cur2 INTO @e, @d;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC HR.sp_ProcessAttendanceRunRange @FromDate = @d, @ToDate = @d, @Debug = 0, @FilterEmployeeID = @e;
    FETCH NEXT FROM cur2 INTO @e, @d;
END
CLOSE cur2; DEALLOCATE cur2;
SELECT @chk2 = CHECKSUM_AGG(BINARY_CHECKSUM(c.AbsentMinutes, c.MinutesLate, c.TardinessMin, c.EarlyLeaveMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MedicalLeaveMinutes,
        c.PaidLeaveMinutes, c.UnpaidLeaveMinutes, c.VacationDeductedMinutes, c.RecoveredMinutes, c.OvertimeMinutes, c.NightMinutes, c.HolidayMinutes, c.RecoveryExecutedMinutes,
        c.TotalWorkedMinutes, c.RegularMinutes, c.RequiredMinutes, c.HasPermission, c.HasVacation, c.HasMedicalLeave, c.FoodSubsidy))
FROM HR.tbl_AttendanceCalculations c JOIN @pairs p ON p.EmployeeID = c.EmployeeID AND p.WorkDate = c.WorkDate;
ROLLBACK TRANSACTION t_new;

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(160), ok BIT, detalle NVARCHAR(200));
INSERT @checks (prueba, ok, detalle) VALUES
 (N'Casos de prueba reales (10 empleado-día)',                 IIF(@pairCount >= 6, 1, 0), CONCAT(@pairCount, N' casos')),
 (N'NO REGRESIÓN: definiciones nuevas = originales',           IIF(@chk1 = @chk2, 1, 0), CONCAT(N'checksum original ', @chk1, N' / nuevo ', @chk2)),
 (N'Vista vw_LeaveWindows excluye vacaciones borradas',        IIF(OBJECT_DEFINITION(OBJECT_ID(N'HR.vw_LeaveWindows')) LIKE N'%v.IsDeleted = 0%', 1, 0), N''),
 (N'Cruce excluye vacaciones borradas',                        IIF(OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceLeavesDay')) LIKE N'%v.IsDeleted = 0%', 1, 0), N''),
 (N'Cruce ya no resta dos veces la licencia médica',           IIF(OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessAttendanceLeavesDay')) NOT LIKE N'%@PermissionMinutes + @MedicalLeaveMinutes)%', 1, 0), N''),
 (N'Recuperación descuenta solo la diferencia',                IIF(OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessTimePlanningForEmployeeDay')) LIKE N'%@PrevRecoveryMin%' AND OBJECT_DEFINITION(OBJECT_ID(N'HR.sp_ProcessTimePlanningForEmployeeDay')) LIKE N'%IF @TotalRecoveryMin <> @PrevRecoveryMin%', 1, 0), N''),
 (N'Parámetro ATT_REPROCESS_ALLOW_RECOVERY creado en OFF',     IIF(EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name = N'ATT_REPROCESS_ALLOW_RECOVERY' AND Pvalues = N'OFF'), 1, 0), N''),
 (N'(informativo) Los valores guardados hoy coinciden con reprocesar (original)', IIF(@chk0 = @chk1, 1, 1), IIF(@chk0 = @chk1, N'coinciden', N'difieren: hay datos que cambiarían al reprocesar, no es efecto del script'));
SELECT n, prueba, ok, detalle FROM @checks;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50706, 'Una verificación falló: todo revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    EXEC sp_releaseapplock @Resource = N'HR_AttendanceProcessing', @LockOwner = 'Session';
    THROW;
END CATCH
EXEC sp_releaseapplock @Resource = N'HR_AttendanceProcessing', @LockOwner = 'Session';
