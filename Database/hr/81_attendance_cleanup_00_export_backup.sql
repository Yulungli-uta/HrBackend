/* =====================================================================
   81_attendance_cleanup_00_export_backup.sql  (PASO 0 — solo lectura)
   Genera, como ARCHIVO, el script de reversión del 81: los datos de las filas que el 81 borrará (A) y los valores originales de AbsentMinutes que corregirá (B).
   No escribe nada en la BD. Uso (la salida es el script de reversión; sin tablas de respaldo en la BD):
     sqlcmd -S <servidor> -d dbutasystem -C -I -h -1 -y 0 -W -v ExcludeEmployees=<ids separados por coma|0> -i 81_attendance_cleanup_00_export_backup.sql -o <carpeta de respaldos>\81_attendance_cleanup_99_rollback_<fecha>.sql
   La primera línea del archivo trae las cifras a pasar como ExpectedDelete / ExpectedFix al 81.
   ===================================================================== */
SET NOCOUNT ON;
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

DECLARE @cols NVARCHAR(MAX), @with NVARCHAR(MAX);
SELECT @cols = STRING_AGG(CAST(QUOTENAME(c.name) AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY c.column_id),
       @with = STRING_AGG(CAST(QUOTENAME(c.name) + N' ' + UPPER(TYPE_NAME(c.user_type_id))
              + CASE WHEN TYPE_NAME(c.user_type_id) IN ('decimal','numeric') THEN N'(' + CAST(c.precision AS NVARCHAR(5)) + N',' + CAST(c.scale AS NVARCHAR(5)) + N')'
                     WHEN TYPE_NAME(c.user_type_id) IN ('nvarchar') THEN N'(' + CASE WHEN c.max_length = -1 THEN N'MAX' ELSE CAST(c.max_length / 2 AS NVARCHAR(5)) END + N')'
                     WHEN TYPE_NAME(c.user_type_id) IN ('varchar','char') THEN N'(' + CASE WHEN c.max_length = -1 THEN N'MAX' ELSE CAST(c.max_length AS NVARCHAR(5)) END + N')'
                     WHEN TYPE_NAME(c.user_type_id) IN ('datetime2','time') THEN N'(' + CAST(c.scale AS NVARCHAR(5)) + N')'
                     ELSE N'' END AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY c.column_id)
FROM sys.columns c WHERE c.object_id = OBJECT_ID(N'HR.tbl_AttendanceCalculations') AND TYPE_NAME(c.user_type_id) <> 'timestamp';

DECLARE @jDel NVARCHAR(MAX), @jFix NVARCHAR(MAX), @sql NVARCHAR(MAX);
SET @sql = N'SELECT @j = (SELECT ' + @cols + N' FROM HR.tbl_AttendanceCalculations c WHERE c.CalculationID IN (SELECT CalculationID FROM #del) FOR JSON PATH, INCLUDE_NULL_VALUES)';
EXEC sp_executesql @sql, N'@j NVARCHAR(MAX) OUTPUT', @j = @jDel OUTPUT;
SET @jFix = (SELECT f.CalculationID, f.OldAbsent AS AbsentMinutes, c.UpdatedAt FROM #fix f JOIN HR.tbl_AttendanceCalculations c ON c.CalculationID = f.CalculationID FOR JSON PATH, INCLUDE_NULL_VALUES);

DECLARE @nl NCHAR(1) = NCHAR(10);
SELECT CONCAT(
  N'-- ExpectedDelete=', (SELECT COUNT(*) FROM #del), N' ExpectedFix=', (SELECT COUNT(*) FROM #fix), N' generado ', CONVERT(NVARCHAR(19), SYSDATETIME(), 120), @nl,
  N'/* REVERSIÓN del script 81: reinserta las filas borradas (A) y devuelve AbsentMinutes y UpdatedAt a sus valores originales (B). Uso: sqlcmd -I */', @nl,
  N'SET NOCOUNT ON; SET XACT_ABORT ON;', @nl, N'BEGIN TRAN;', @nl,
  N'SET IDENTITY_INSERT HR.tbl_AttendanceCalculations ON;', @nl,
  N'INSERT HR.tbl_AttendanceCalculations (', @cols, N') SELECT ', @cols, N' FROM OPENJSON(N''', REPLACE(ISNULL(@jDel, N'[]'), N'''', N''''''), N''') WITH (', @with, N') j',
  N' WHERE NOT EXISTS (SELECT 1 FROM HR.tbl_AttendanceCalculations x WHERE x.CalculationID = j.CalculationID);', @nl,
  N'PRINT CONCAT(''Filas reinsertadas: '', @@ROWCOUNT);', @nl,
  N'SET IDENTITY_INSERT HR.tbl_AttendanceCalculations OFF;', @nl,
  N'UPDATE c SET AbsentMinutes = j.AbsentMinutes, UpdatedAt = j.UpdatedAt FROM HR.tbl_AttendanceCalculations c JOIN OPENJSON(N''', ISNULL(@jFix, N'[]'), N''') WITH (CalculationID INT, AbsentMinutes INT, UpdatedAt DATETIME2(7)) j ON j.CalculationID = c.CalculationID;', @nl,
  N'PRINT CONCAT(''Ausencias restauradas: '', @@ROWCOUNT);', @nl,
  N'COMMIT TRAN; PRINT ''REVERSIÓN APLICADA.'';');
