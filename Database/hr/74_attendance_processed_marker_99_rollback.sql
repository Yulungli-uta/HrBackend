/* =====================================================================
   74_attendance_processed_marker_99_rollback.sql
   Reversión de 74_attendance_processed_marker_01_apply.sql: elimina la vista, las 2 columnas AttendanceProcessed y los 3 parámetros ATT_REPROCESS_*.
   Solo se pierde el marcador (se puede volver a generar con la línea base). No toca estados, fechas ni saldos.
   Si la tarea de reproceso ya está en modo ON, pásela a OFF antes.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
BEGIN TRAN;
IF OBJECT_ID(N'HR.vw_AttendancePendingLeaves', N'V') IS NOT NULL DROP VIEW HR.vw_AttendancePendingLeaves;
IF COL_LENGTH(N'HR.tbl_Permissions', N'AttendanceProcessed') IS NOT NULL ALTER TABLE HR.tbl_Permissions DROP COLUMN AttendanceProcessed;
IF COL_LENGTH(N'HR.tbl_Vacations', N'AttendanceProcessed') IS NOT NULL ALTER TABLE HR.tbl_Vacations DROP COLUMN AttendanceProcessed;
DELETE FROM HR.tbl_Parameters WHERE name LIKE N'ATT[_]REPROCESS[_]%';
COMMIT TRAN; PRINT 'REVERSIÓN APLICADA.';
