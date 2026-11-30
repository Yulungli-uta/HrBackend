/* =====================================================================
   72_vacations_regularize_status_00_backup.sql
   Respaldo previo a 72_vacations_regularize_status_01_apply.sql (tabla espejo de HR.tbl_Vacations; no sobrescribe si existe).
   ===================================================================== */
SET NOCOUNT ON;
IF OBJECT_ID(N'HR.tbl_Vacations_bak_20261127', N'U') IS NULL
    SELECT * INTO HR.tbl_Vacations_bak_20261127 FROM HR.tbl_Vacations;
SELECT (SELECT COUNT(*) FROM HR.tbl_Vacations) origen, (SELECT COUNT(*) FROM HR.tbl_Vacations_bak_20261127) respaldo;
