/* =====================================================================
   81_attendance_cleanup_01_apply.sql
   LIMPIEZA de filas históricas de HR.tbl_AttendanceCalculations generadas por defectos ya corregidos (script 80). NO se ejecuta sola: requiere el
   respaldo en archivo (paso 0) y -v Commit=1 explícito. Con -v Commit=0 simula y revierte.
     A) BORRA las filas de empleados INACTIVOS posteriores a su última picada que no tienen ningún efecto (0 trabajado, 0 permiso/vacación/justificación/
        médica/recuperación/horas extra, sin ajuste manual ni guardia): son ausencias falsas porque el cruce siguió procesando a quien ya salió.
        Las filas con algún efecto SE CONSERVAN.
     B) CORRIGE AbsentMinutes = 0 donde RequiredMinutes = 0 (ausencia sin nada requerido: fin de semana/feriado trabajado). No borra nada.
   Orden obligatorio: 1) migrar las picadas del biométrico (82), 2) paso 0 (respaldo), 3) este script. Sin las picadas al día, un inactivo con actividad real
   quedaría sin picadas "posteriores" y el criterio A no sería confiable: por eso el script exige -v MinPunchDate (última fecha esperada de picadas del biométrico).
   Uso (sqlcmd -I):  -v Commit=0|1  -v MinPunchDate=2026-11-25  -v ExpectedDelete=<n|-1>  -v ExpectedFix=<n|-1>  -v SkipPunchGuard=0|1  -v ExcludeEmployees=<ids separados por coma|0>
     ExcludeEmployees: EmployeeID que NO se limpian (p. ej. inactivos con contrato vigente posterior a su última picada, a validar con RRHH). 0 = ninguno.
     ExpectedDelete/ExpectedFix: las cifras que dio el paso 0 (si no coinciden se aborta); -1 = no comprobar (solo simulación).
     SkipPunchGuard=1: omite la exigencia de picadas al día (SOLO para simular).
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50810, 'Commit debe ser 0 o 1.', 1;
IF '$(SkipPunchGuard)' NOT IN ('0','1') THROW 50811, 'SkipPunchGuard debe ser 0 o 1.', 1;

DECLARE @lock INT;
EXEC @lock = sp_getapplock @Resource = N'HR_AttendanceProcessing', @LockMode = 'Exclusive', @LockOwner = 'Session', @LockTimeout = 120000;
IF @lock < 0 THROW 50812, 'No se obtuvo el candado de asistencia: hay un proceso en curso. Reintente en unos minutos.', 1;

BEGIN TRY
    DECLARE @minPunch DATE = TRY_CAST('$(MinPunchDate)' AS DATE);
    DECLARE @lastLegacy DATETIME2 = (SELECT MAX(PunchTime) FROM HR.tbl_AttendancePunches WHERE DeviceID IS NULL);
    IF '$(SkipPunchGuard)' = '0' AND (@minPunch IS NULL OR @lastLegacy IS NULL OR @lastLegacy < CAST(@minPunch AS DATETIME2))
        THROW 50813, 'Las picadas del biométrico no están al día (última picada del origen antiguo anterior a MinPunchDate): migre primero las picadas (script 82).', 1;

    BEGIN TRAN;

    CREATE TABLE #del (CalculationID INT NOT NULL PRIMARY KEY);
    CREATE TABLE #fix (CalculationID INT NOT NULL PRIMARY KEY, OldAbsent INT NOT NULL);

    INSERT #del (CalculationID)
    SELECT c.CalculationID
    FROM HR.tbl_AttendanceCalculations c
    JOIN HR.tbl_Employees e ON e.EmployeeID = c.EmployeeID
    WHERE e.IsActive = 0
      AND NOT EXISTS (SELECT 1 FROM HR.tbl_AttendancePunches p WHERE p.EmployeeID = c.EmployeeID AND p.PunchTime >= CAST(c.WorkDate AS DATETIME2))
      AND c.TotalWorkedMinutes = 0 AND c.PermissionMinutes = 0 AND c.VacationMinutes = 0 AND c.JustificationMinutes = 0 AND c.RecoveredMinutes = 0
      AND c.MedicalLeaveMinutes = 0 AND c.OvertimeMinutes = 0
      AND c.HasManualAdjustment = 0 AND c.HasPermission = 0 AND c.HasVacation = 0 AND c.HasJustification = 0 AND c.HasMedicalLeave = 0
      AND c.CalculationSource = N'System' AND c.GuardShiftPlanningID IS NULL
      AND c.EmployeeID NOT IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT('$(ExcludeEmployees)', ','));

    INSERT #fix (CalculationID, OldAbsent)
    SELECT c.CalculationID, c.AbsentMinutes
    FROM HR.tbl_AttendanceCalculations c
    WHERE c.RequiredMinutes = 0 AND c.AbsentMinutes > 0 AND c.HasManualAdjustment = 0 AND c.CalculationSource = N'System'
      AND NOT EXISTS (SELECT 1 FROM #del d WHERE d.CalculationID = c.CalculationID);

    DECLARE @nDel INT = (SELECT COUNT(*) FROM #del), @nFix INT = (SELECT COUNT(*) FROM #fix);
    DECLARE @expDel INT = TRY_CAST('$(ExpectedDelete)' AS INT), @expFix INT = TRY_CAST('$(ExpectedFix)' AS INT);
    IF @expDel IS NULL OR @expFix IS NULL THROW 50814, 'ExpectedDelete/ExpectedFix deben ser enteros (-1 para no comprobar).', 1;
    IF (@expDel >= 0 AND @nDel <> @expDel) OR (@expFix >= 0 AND @nFix <> @expFix)
        THROW 50815, 'Las cifras no coinciden con las del respaldo (los datos cambiaron): repita el paso 0 y vuelva a intentar.', 1;

    -- Totales y huella de lo que NO se debe tocar (empleados activos fuera de #fix)
    DECLARE @totalBefore INT = (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations);
    DECLARE @activeBefore BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(c.CalculationID, c.AbsentMinutes, c.TotalWorkedMinutes, c.RequiredMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MinutesLate, c.UpdatedAt))
        FROM HR.tbl_AttendanceCalculations c JOIN HR.tbl_Employees e ON e.EmployeeID = c.EmployeeID
        WHERE e.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM #fix f WHERE f.CalculationID = c.CalculationID));
    DECLARE @delWithEffect INT = (SELECT COUNT(*) FROM #del d JOIN HR.tbl_AttendanceCalculations c ON c.CalculationID = d.CalculationID
        WHERE c.PermissionMinutes > 0 OR c.VacationMinutes > 0 OR c.JustificationMinutes > 0 OR c.MedicalLeaveMinutes > 0 OR c.TotalWorkedMinutes > 0 OR c.OvertimeMinutes > 0);
    DECLARE @delActive INT = (SELECT COUNT(*) FROM #del d JOIN HR.tbl_AttendanceCalculations c ON c.CalculationID = d.CalculationID JOIN HR.tbl_Employees e ON e.EmployeeID = c.EmployeeID WHERE e.IsActive = 1);
    DECLARE @delEmployees INT = (SELECT COUNT(DISTINCT c.EmployeeID) FROM #del d JOIN HR.tbl_AttendanceCalculations c ON c.CalculationID = d.CalculationID);

    DELETE c FROM HR.tbl_AttendanceCalculations c JOIN #del d ON d.CalculationID = c.CalculationID;
    DECLARE @deleted INT = @@ROWCOUNT;
    UPDATE c SET AbsentMinutes = 0, UpdatedAt = GETDATE()
    FROM HR.tbl_AttendanceCalculations c JOIN #fix f ON f.CalculationID = c.CalculationID;
    DECLARE @fixed INT = @@ROWCOUNT;

    DECLARE @totalAfter INT = (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations);
    DECLARE @activeAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(c.CalculationID, c.AbsentMinutes, c.TotalWorkedMinutes, c.RequiredMinutes, c.PermissionMinutes, c.VacationMinutes, c.JustificationMinutes, c.MinutesLate, c.UpdatedAt))
        FROM HR.tbl_AttendanceCalculations c JOIN HR.tbl_Employees e ON e.EmployeeID = c.EmployeeID
        WHERE e.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM #fix f WHERE f.CalculationID = c.CalculationID));
    DECLARE @remainingA INT = (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations c JOIN HR.tbl_Employees e ON e.EmployeeID = c.EmployeeID
        WHERE e.IsActive = 0 AND NOT EXISTS (SELECT 1 FROM HR.tbl_AttendancePunches p WHERE p.EmployeeID = c.EmployeeID AND p.PunchTime >= CAST(c.WorkDate AS DATETIME2))
          AND c.TotalWorkedMinutes = 0 AND c.PermissionMinutes = 0 AND c.VacationMinutes = 0 AND c.JustificationMinutes = 0 AND c.RecoveredMinutes = 0
          AND c.MedicalLeaveMinutes = 0 AND c.OvertimeMinutes = 0 AND c.HasManualAdjustment = 0 AND c.HasPermission = 0 AND c.HasVacation = 0
          AND c.HasJustification = 0 AND c.HasMedicalLeave = 0 AND c.CalculationSource = N'System' AND c.GuardShiftPlanningID IS NULL
          AND c.EmployeeID NOT IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT('$(ExcludeEmployees)', ',')));
    DECLARE @remainingB INT = (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations WHERE RequiredMinutes = 0 AND AbsentMinutes > 0 AND HasManualAdjustment = 0 AND CalculationSource = N'System');

    DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(170), ok BIT, detalle NVARCHAR(200));
    INSERT @checks (prueba, ok, detalle) VALUES
     (N'A) Filas a borrar (inactivos tras su última picada, sin efecto)',           IIF(@nDel = @deleted, 1, 0), CONCAT(@deleted, N' filas de ', @delEmployees, N' empleados')),
     (N'A) Ninguna fila a borrar tiene efecto (trabajado/permiso/vacación/etc.)',   IIF(@delWithEffect = 0, 1, 0), CONCAT(@delWithEffect, N' con efecto')),
     (N'A) Ninguna fila a borrar es de un empleado ACTIVO',                          IIF(@delActive = 0, 1, 0), CONCAT(@delActive, N' de activos')),
     (N'B) Filas con ausencia y 0 requerido corregidas a 0',                          IIF(@nFix = @fixed, 1, 0), CONCAT(@fixed, N' filas')),
     (N'Total de filas = antes - borradas',                                          IIF(@totalAfter = @totalBefore - @deleted, 1, 0), CONCAT(@totalBefore, N' -> ', @totalAfter)),
     (N'Empleados ACTIVOS: huella de sus filas idéntica (nada tocado)',              IIF(ISNULL(@activeBefore, 0) = ISNULL(@activeAfter, 0), 1, 0), CONCAT(@activeBefore, N' / ', @activeAfter)),
     (N'Después: 0 filas de inactivos por borrar y 0 con ausencia sin requerido',    IIF(@remainingA = 0 AND @remainingB = 0, 1, 0), CONCAT(@remainingA, N' / ', @remainingB));
    SELECT n, prueba, ok, detalle FROM @checks;
    IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50816, 'Una verificación falló: todo revertido.', 1; END

    IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
    ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    EXEC sp_releaseapplock @Resource = N'HR_AttendanceProcessing', @LockOwner = 'Session';
    THROW;
END CATCH
EXEC sp_releaseapplock @Resource = N'HR_AttendanceProcessing', @LockOwner = 'Session';
