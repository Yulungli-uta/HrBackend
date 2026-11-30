/* =====================================================================
   74_attendance_processed_marker_01_apply.sql
   FASE 1 — Marcador "procesado en asistencia" para permisos y vacaciones (UNA columna por tabla) + vista de pendientes + línea base.
   Problema: un permiso/vacación aprobado, editado, rechazado o cancelado DESPUÉS de que el cruce de picadas ya calculó esos días
   (el job de las 07:00 solo procesa el día anterior) deja la asistencia desactualizada, y nada lo detecta ni lo corrige.
   Solución: cada registro guarda en AttendanceProcessed la "huella" de los campos que afectan la asistencia en el momento en que se procesó.
   Si la huella actual es distinta (o no hay huella y el registro tiene efecto), el registro está PENDIENTE. Cualquier escritura (servicio, SQL, job)
   lo invalida sola: no depende de acordarse de apagar un indicador.
   Valor de la columna:  'OK:<huella>' procesado | 'NA:<huella>' no aplica (empleado sin horario) | 'REVIEW:<huella>' revisión manual (más antiguo que el tope).
   Este script:
     - agrega HR.tbl_Permissions.AttendanceProcessed y HR.tbl_Vacations.AttendanceProcessed (VARCHAR(80) NULL; EF no las mapea)
     - crea la vista HR.vw_AttendancePendingLeaves (única definición de la huella y de "pendiente")
     - línea base: marca todos los registros existentes como procesados con su huella actual (el análisis de 90 días no encontró pendientes)
     - 3 parámetros: ATT_REPROCESS_MODE (OFF), ATT_REPROCESS_MAX_DAYS (60), ATT_REPROCESS_BATCH (50)
   NO cambia estados, fechas ni saldos. Las vacaciones se borran de forma lógica (IsDeleted): la huella lo considera. (Aparte: el cruce y vw_LeaveWindows
   no filtran IsDeleted: 2 vacaciones borradas siguen contando; se corrige en otra fase.)
   Nota: la línea base actualiza RowVersion de las filas (efecto normal de un UPDATE): quien tenga una pantalla de edición abierta en ese instante verá un
   conflicto de concurrencia una vez. Aplicar en horario de baja actividad.

   Uso (sqlcmd -I):  -v Commit=0  simula y revierte;  -v Commit=1  aplica. Aborta con THROW si alguna verificación falla.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50600, 'Commit debe ser 0 o 1.', 1;
IF COL_LENGTH(N'HR.tbl_Permissions', N'AttendanceProcessed') IS NOT NULL OR COL_LENGTH(N'HR.tbl_Vacations', N'AttendanceProcessed') IS NOT NULL
   OR OBJECT_ID(N'HR.vw_AttendancePendingLeaves', N'V') IS NOT NULL
    THROW 50601, 'El marcador de procesado en asistencia ya existe.', 1;
IF EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name LIKE N'ATT[_]REPROCESS[_]%')
    THROW 50602, 'Ya existen parámetros ATT_REPROCESS_*.', 1;

BEGIN TRAN;

ALTER TABLE HR.tbl_Permissions ADD AttendanceProcessed VARCHAR(80) NULL;
ALTER TABLE HR.tbl_Vacations   ADD AttendanceProcessed VARCHAR(80) NULL;

-- Vista: ÚNICA definición de la huella y de "pendiente". Se crea con EXEC porque CREATE VIEW debe ir sola en su lote.
EXEC (N'
CREATE VIEW HR.vw_AttendancePendingLeaves AS
SELECT
    d.SourceType, d.SourceID, d.EmployeeID, d.FromDate, d.ToDate, d.HasEffect, d.Fingerprint,
    d.ProcessedState, d.ProcessedFingerprint,
    CAST(CASE WHEN d.ProcessedFingerprint IS NULL THEN d.HasEffect
              WHEN d.ProcessedFingerprint <> d.Fingerprint THEN 1 ELSE 0 END AS bit) AS IsPending,
    CAST(CASE WHEN d.ProcessedFingerprint IS NULL AND d.HasEffect = 1 THEN ''NEVER_PROCESSED''
              WHEN d.ProcessedFingerprint <> d.Fingerprint THEN ''CHANGED'' END AS varchar(20)) AS PendingReason,
    CAST(CASE WHEN d.FromDate < CAST(SYSDATETIME() AS date) THEN 1 ELSE 0 END AS bit) AS HasPastDays,
    d.FromDate AS PastFromDate,
    CASE WHEN d.ToDate < CAST(SYSDATETIME() AS date) THEN d.ToDate ELSE DATEADD(day, -1, CAST(SYSDATETIME() AS date)) END AS PastToDate
FROM (
    SELECT l.SourceType, l.SourceID, l.EmployeeID, l.FromDate, l.ToDate, l.HasEffect, l.Fingerprint,
           CAST(CASE WHEN l.AttendanceProcessed IS NULL THEN ''NONE'' ELSE LEFT(l.AttendanceProcessed, CHARINDEX('':'', l.AttendanceProcessed) - 1) END AS varchar(10)) AS ProcessedState,
           CASE WHEN l.AttendanceProcessed IS NULL THEN NULL ELSE SUBSTRING(l.AttendanceProcessed, CHARINDEX('':'', l.AttendanceProcessed) + 1, 64) END AS ProcessedFingerprint
    FROM (
        SELECT CAST(''P'' AS char(1)) AS SourceType, p.PermissionID AS SourceID, p.EmployeeID,
               CAST(p.StartDate AS date) AS FromDate, CAST(p.EndDate AS date) AS ToDate,
               CAST(CASE WHEN p.Status = ''Approved'' THEN 1 ELSE 0 END AS bit) AS HasEffect,
               CONVERT(varchar(64), HASHBYTES(''SHA2_256'', CONCAT_WS(''|'', ''P'', p.EmployeeID, CONVERT(varchar(30), p.StartDate, 126), CONVERT(varchar(30), p.EndDate, 126),
                   CAST(ISNULL(p.HourTaken, -1) AS varchar(20)), p.PermissionTypeID, CAST(p.ChargedToVacation AS int), CASE WHEN p.Status = ''Approved'' THEN 1 ELSE 0 END)), 2) AS Fingerprint,
               p.AttendanceProcessed
        FROM HR.tbl_Permissions p
        UNION ALL
        SELECT CAST(''V'' AS char(1)), v.VacationID, v.EmployeeID, v.StartDate, v.EndDate,
               CAST(CASE WHEN v.IsDeleted = 0 AND v.Status IN (''Planned'', ''Approved'', ''InProgress'', ''Completed'') THEN 1 ELSE 0 END AS bit),
               CONVERT(varchar(64), HASHBYTES(''SHA2_256'', CONCAT_WS(''|'', ''V'', v.EmployeeID, CONVERT(varchar(10), v.StartDate, 23), CONVERT(varchar(10), v.EndDate, 23),
                   CASE WHEN v.IsDeleted = 0 AND v.Status IN (''Planned'', ''Approved'', ''InProgress'', ''Completed'') THEN 1 ELSE 0 END)), 2),
               v.AttendanceProcessed
        FROM HR.tbl_Vacations v
    ) l
) d;');

-- Línea base: todo lo existente queda marcado como procesado con su huella actual
DECLARE @totalPerm INT = (SELECT COUNT(*) FROM HR.tbl_Permissions), @totalVac INT = (SELECT COUNT(*) FROM HR.tbl_Vacations);
EXEC (N'UPDATE p SET p.AttendanceProcessed = ''OK:'' + w.Fingerprint FROM HR.tbl_Permissions p JOIN HR.vw_AttendancePendingLeaves w ON w.SourceType = ''P'' AND w.SourceID = p.PermissionID;');
EXEC (N'UPDATE v SET v.AttendanceProcessed = ''OK:'' + w.Fingerprint FROM HR.tbl_Vacations v JOIN HR.vw_AttendancePendingLeaves w ON w.SourceType = ''V'' AND w.SourceID = v.VacationID;');

INSERT HR.tbl_Parameters (name, Pvalues, Description, DataType, IsActive) VALUES
 (N'ATT_REPROCESS_MODE',     N'OFF', N'Reproceso automático de asistencia por cambios tardíos en permisos/vacaciones: OFF (solo informa los pendientes) u ON (reprocesa)', N'TEXTO', 1),
 (N'ATT_REPROCESS_MAX_DAYS', N'60',  N'Reproceso de asistencia: antigüedad máxima (días) para reprocesar solo; más antiguo queda en revisión manual (descuentos y subsidios mensuales ya liquidados)', N'NUMERO', 1),
 (N'ATT_REPROCESS_BATCH',    N'50',  N'Reproceso de asistencia: máximo de registros pendientes que se procesan por ciclo', N'NUMERO', 1);

-- Pruebas de comportamiento dentro de la transacción (cada una se revierte con su punto de guardado)
DECLARE @pid INT = (SELECT TOP 1 PermissionID FROM HR.tbl_Permissions WHERE Status = 'Approved' ORDER BY PermissionID DESC);
DECLARE @vid INT = (SELECT TOP 1 VacationID FROM HR.tbl_Vacations WHERE Status = 'Completed' AND IsDeleted = 0 ORDER BY VacationID DESC);
DECLARE @okPermChange BIT = 0, @okPermReject BIT = 0, @okVacMove BIT = 0, @okVacCancel BIT = 0, @okVacDelete BIT = 0;

SAVE TRANSACTION t_perm_change;
UPDATE HR.tbl_Permissions SET HourTaken = ISNULL(HourTaken, 0) + 1 WHERE PermissionID = @pid;
SELECT @okPermChange = IIF(IsPending = 1 AND PendingReason = 'CHANGED', 1, 0) FROM HR.vw_AttendancePendingLeaves WHERE SourceType = 'P' AND SourceID = @pid;
ROLLBACK TRANSACTION t_perm_change;

SAVE TRANSACTION t_perm_reject;
UPDATE HR.tbl_Permissions SET Status = 'Rejected' WHERE PermissionID = @pid;
SELECT @okPermReject = IIF(IsPending = 1 AND PendingReason = 'CHANGED', 1, 0) FROM HR.vw_AttendancePendingLeaves WHERE SourceType = 'P' AND SourceID = @pid;
ROLLBACK TRANSACTION t_perm_reject;

SAVE TRANSACTION t_vac_move;
UPDATE HR.tbl_Vacations SET Status = 'InProgress' WHERE VacationID = @vid;   -- Completed -> InProgress: ambos cuentan como licencia, NO debe quedar pendiente
SELECT @okVacMove = IIF(IsPending = 0, 1, 0) FROM HR.vw_AttendancePendingLeaves WHERE SourceType = 'V' AND SourceID = @vid;
ROLLBACK TRANSACTION t_vac_move;

SAVE TRANSACTION t_vac_cancel;
UPDATE HR.tbl_Vacations SET Status = 'Canceled' WHERE VacationID = @vid;      -- deja de contar: SÍ debe quedar pendiente
SELECT @okVacCancel = IIF(IsPending = 1 AND PendingReason = 'CHANGED', 1, 0) FROM HR.vw_AttendancePendingLeaves WHERE SourceType = 'V' AND SourceID = @vid;
ROLLBACK TRANSACTION t_vac_cancel;

SAVE TRANSACTION t_vac_delete;
UPDATE HR.tbl_Vacations SET IsDeleted = 1 WHERE VacationID = @vid;            -- borrado lógico: SÍ debe quedar pendiente
SELECT @okVacDelete = IIF(IsPending = 1 AND PendingReason = 'CHANGED', 1, 0) FROM HR.vw_AttendancePendingLeaves WHERE SourceType = 'V' AND SourceID = @vid;
ROLLBACK TRANSACTION t_vac_delete;

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(140), ok BIT, detalle NVARCHAR(200));
INSERT @checks (prueba, ok, detalle) VALUES
 (N'Existen las 2 columnas nuevas',                         IIF(COL_LENGTH(N'HR.tbl_Permissions', N'AttendanceProcessed') IS NOT NULL AND COL_LENGTH(N'HR.tbl_Vacations', N'AttendanceProcessed') IS NOT NULL, 1, 0), N''),
 (N'La vista cubre todos los permisos y vacaciones',        IIF((SELECT COUNT(*) FROM HR.vw_AttendancePendingLeaves) = @totalPerm + @totalVac, 1, 0), CONCAT(@totalPerm, N' permisos + ', @totalVac, N' vacaciones')),
 (N'Línea base: ningún registro sin marcador',              IIF(NOT EXISTS (SELECT 1 FROM HR.tbl_Permissions WHERE AttendanceProcessed IS NULL) AND NOT EXISTS (SELECT 1 FROM HR.tbl_Vacations WHERE AttendanceProcessed IS NULL), 1, 0), N''),
 (N'Línea base: 0 pendientes',                              IIF((SELECT COUNT(*) FROM HR.vw_AttendancePendingLeaves WHERE IsPending = 1) = 0, 1, 0), N''),
 (N'Prueba: cambiar horas de un permiso lo deja pendiente', @okPermChange, CONCAT(N'PermissionID ', @pid)),
 (N'Prueba: rechazar un permiso aprobado lo deja pendiente', @okPermReject, N''),
 (N'Prueba: mover vacación Completada->En curso NO es pendiente', @okVacMove, CONCAT(N'VacationID ', @vid)),
 (N'Prueba: cancelar una vacación la deja pendiente',       @okVacCancel, N''),
 (N'Prueba: borrado lógico de una vacación la deja pendiente', @okVacDelete, N''),
 (N'Tras las pruebas todo volvió a 0 pendientes',           IIF((SELECT COUNT(*) FROM HR.vw_AttendancePendingLeaves WHERE IsPending = 1) = 0, 1, 0), N''),
 (N'Se crearon los 3 parámetros (modo OFF)',                IIF((SELECT COUNT(*) FROM HR.tbl_Parameters WHERE name LIKE N'ATT[_]REPROCESS[_]%') = 3 AND EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name = N'ATT_REPROCESS_MODE' AND Pvalues = N'OFF'), 1, 0), N'');
SELECT n, prueba, ok, detalle FROM @checks;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50603, 'Una verificación falló: todo revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
