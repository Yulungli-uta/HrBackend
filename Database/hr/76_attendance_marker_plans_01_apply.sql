/* =====================================================================
   76_attendance_marker_plans_01_apply.sql
   FASE 6 — Marcador "procesado en asistencia" para planes masivos de vacaciones (HR.tbl_MassVacationPlan) y planificación de horas extra /
   recuperación (HR.tbl_TimePlanning), con la misma huella que el script 74. Solo agrega una columna a cada tabla, una vista y el estado
   inicial 'OK:' + huella (lo ya existente se da por procesado: el cruce diario lo calculó). Nada se reprocesa por este script.
   Uso (sqlcmd -I):  -v Commit=0 simula y revierte;  -v Commit=1 aplica.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50760, 'Commit debe ser 0 o 1.', 1;
IF COL_LENGTH('HR.tbl_MassVacationPlan', 'AttendanceProcessed') IS NOT NULL OR COL_LENGTH('HR.tbl_TimePlanning', 'AttendanceProcessed') IS NOT NULL
    THROW 50761, 'El marcador de planes ya existe.', 1;
IF OBJECT_ID(N'HR.vw_AttendancePendingLeaves', N'V') IS NULL THROW 50762, 'Falta el script 74.', 1;

BEGIN TRY
BEGIN TRAN;
EXEC (N'ALTER TABLE HR.tbl_MassVacationPlan ADD AttendanceProcessed VARCHAR(80) NULL;');
EXEC (N'ALTER TABLE HR.tbl_TimePlanning ADD AttendanceProcessed VARCHAR(80) NULL;');

EXEC (N'
CREATE VIEW HR.vw_AttendancePendingPlans AS
SELECT
    d.SourceType, d.SourceID, d.FromDate, d.ToDate, d.HasEffect, d.Fingerprint, d.ProcessedState, d.ProcessedFingerprint,
    CAST(CASE WHEN d.ProcessedFingerprint IS NULL THEN d.HasEffect WHEN d.ProcessedFingerprint <> d.Fingerprint THEN 1 ELSE 0 END AS bit) AS IsPending,
    CAST(CASE WHEN d.ProcessedFingerprint IS NULL AND d.HasEffect = 1 THEN ''NEVER_PROCESSED'' WHEN d.ProcessedFingerprint <> d.Fingerprint THEN ''CHANGED'' END AS varchar(20)) AS PendingReason,
    d.FromDate AS PastFromDate,
    CASE WHEN d.ToDate < CAST(SYSDATETIME() AS date) THEN d.ToDate ELSE DATEADD(day, -1, CAST(SYSDATETIME() AS date)) END AS PastToDate,
    CAST(CASE WHEN d.FromDate < CAST(SYSDATETIME() AS date) THEN 1 ELSE 0 END AS bit) AS HasPastDays
FROM (
    SELECT l.SourceType, l.SourceID, l.FromDate, l.ToDate, l.HasEffect, l.Fingerprint,
           CAST(CASE WHEN l.AttendanceProcessed IS NULL THEN ''NONE'' ELSE LEFT(l.AttendanceProcessed, CHARINDEX('':'', l.AttendanceProcessed) - 1) END AS varchar(10)) AS ProcessedState,
           CASE WHEN l.AttendanceProcessed IS NULL THEN NULL ELSE SUBSTRING(l.AttendanceProcessed, CHARINDEX('':'', l.AttendanceProcessed) + 1, 64) END AS ProcessedFingerprint
    FROM (
        SELECT CAST(''M'' AS char(1)) AS SourceType, m.PlanId AS SourceID, m.StartDate AS FromDate, m.EndDate AS ToDate,
               CAST(CASE WHEN m.IsDeleted = 0 AND m.StatusTypeId IN (SELECT rt.TypeID FROM HR.ref_Types rt WHERE rt.Category = ''MASS_VACATION_PLAN_STATUS'' AND rt.Name IN (''IN_PROGRESS'',''FINISHED'')) THEN 1 ELSE 0 END AS bit) AS HasEffect,
               CONVERT(varchar(64), HASHBYTES(''SHA2_256'', CONCAT_WS(''|'', ''M'', ISNULL(CAST(m.DepartmentId AS varchar(12)), ''ALL''), CONVERT(varchar(10), m.StartDate, 23), CONVERT(varchar(10), m.EndDate, 23),
                   ISNULL(CONVERT(varchar(8), m.StartTime, 108), ''-''), ISNULL(CONVERT(varchar(8), m.EndTime, 108), ''-''),
                   CASE WHEN m.IsDeleted = 0 AND m.StatusTypeId IN (SELECT rt.TypeID FROM HR.ref_Types rt WHERE rt.Category = ''MASS_VACATION_PLAN_STATUS'' AND rt.Name IN (''IN_PROGRESS'',''FINISHED'')) THEN 1 ELSE 0 END,
                   (SELECT CAST(COUNT(*) AS varchar(10)) + ''/'' + CAST(ISNULL(SUM(CAST(x.EmployeeId AS bigint)), 0) AS varchar(20)) FROM HR.tbl_MassVacationPlanExclusion x WHERE x.PlanId = m.PlanId))), 2) AS Fingerprint,
               m.AttendanceProcessed
        FROM HR.tbl_MassVacationPlan m
        UNION ALL
        SELECT CAST(''T'' AS char(1)), t.PlanID, t.StartDate, t.EndDate,
               CAST(CASE WHEN ISNULL(st.Name, '''') NOT IN (''Cancelado'', ''Rechazado'') THEN 1 ELSE 0 END AS bit),
               CONVERT(varchar(64), HASHBYTES(''SHA2_256'', CONCAT_WS(''|'', ''T'', t.PlanType, CONVERT(varchar(10), t.StartDate, 23), CONVERT(varchar(10), t.EndDate, 23),
                   ISNULL(CONVERT(varchar(8), t.StartTime, 108), ''-''), ISNULL(CONVERT(varchar(8), t.EndTime, 108), ''-''), ISNULL(t.OvertimeType, ''-''), CAST(ISNULL(t.Factor, 0) AS varchar(20)),
                   CASE WHEN ISNULL(st.Name, '''') NOT IN (''Cancelado'', ''Rechazado'') THEN 1 ELSE 0 END,
                   (SELECT CAST(COUNT(*) AS varchar(10)) + ''/'' + CAST(ISNULL(SUM(CAST(e.EmployeeID AS bigint)), 0) AS varchar(20)) FROM HR.tbl_TimePlanningEmployees e WHERE e.PlanID = t.PlanID))), 2),
               t.AttendanceProcessed
        FROM HR.tbl_TimePlanning t
        LEFT JOIN HR.ref_Types st ON st.TypeID = t.PlanStatusTypeID AND st.Category = ''PLAN_STATUS''
    ) l
) d;');

-- Estado inicial: todo lo existente se da por procesado
UPDATE m SET AttendanceProcessed = 'OK:' + v.Fingerprint FROM HR.tbl_MassVacationPlan m JOIN HR.vw_AttendancePendingPlans v ON v.SourceType = 'M' AND v.SourceID = m.PlanId;
UPDATE t SET AttendanceProcessed = 'OK:' + v.Fingerprint FROM HR.tbl_TimePlanning t JOIN HR.vw_AttendancePendingPlans v ON v.SourceType = 'T' AND v.SourceID = t.PlanID;

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(160), ok BIT, detalle NVARCHAR(100));
DECLARE @nM INT = (SELECT COUNT(*) FROM HR.tbl_MassVacationPlan), @nT INT = (SELECT COUNT(*) FROM HR.tbl_TimePlanning);
DECLARE @pending INT = (SELECT COUNT(*) FROM HR.vw_AttendancePendingPlans WHERE IsPending = 1);
DECLARE @viewRows INT = (SELECT COUNT(*) FROM HR.vw_AttendancePendingPlans);
INSERT @checks (prueba, ok, detalle) VALUES
 (N'La vista ve todos los planes', IIF(@viewRows = @nM + @nT, 1, 0), CONCAT(@viewRows, N' / ', @nM + @nT)),
 (N'Ninguno queda pendiente tras el estado inicial', IIF(@pending = 0, 1, 0), CONCAT(@pending, N' pendientes'));
-- Prueba de sensibilidad (revertida): cambiar la fecha de un plan de horas extra lo vuelve pendiente
IF @nT > 0
BEGIN
    SAVE TRANSACTION t_probe;
    DECLARE @pid INT = (SELECT TOP 1 PlanID FROM HR.tbl_TimePlanning ORDER BY PlanID);
    UPDATE HR.tbl_TimePlanning SET EndDate = DATEADD(day, 1, EndDate) WHERE PlanID = @pid;
    INSERT @checks (prueba, ok, detalle) SELECT N'Editar un plan lo marca pendiente (CHANGED)', IIF(IsPending = 1 AND PendingReason = 'CHANGED', 1, 0), PendingReason FROM HR.vw_AttendancePendingPlans WHERE SourceType = 'T' AND SourceID = @pid;
    ROLLBACK TRANSACTION t_probe;
END
SELECT n, prueba, ok, detalle FROM @checks;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50763, 'Una verificación falló: todo revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    THROW;
END CATCH
