/* =====================================================================
   75_attendance_cross_fixes_99_rollback.sql
   Para revertir el script 75: ejecutar 75_attendance_cross_fixes_originals.sql (definiciones originales, CREATE OR ALTER) con sqlcmd -I
   y luego este archivo, que elimina el parámetro ATT_REPROCESS_ALLOW_RECOVERY.
   ===================================================================== */
SET NOCOUNT ON;
DELETE FROM HR.tbl_Parameters WHERE name = N'ATT_REPROCESS_ALLOW_RECOVERY';
PRINT 'Parámetro eliminado.';
