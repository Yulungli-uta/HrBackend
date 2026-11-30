/* 72_vacations_regularize_status_99_rollback.sql: restaura Status/UpdatedAt de las vacaciones desde HR.tbl_Vacations_bak_20261127. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF OBJECT_ID(N'HR.tbl_Vacations_bak_20261127', N'U') IS NULL THROW 50383, 'No existe el respaldo.', 1;
BEGIN TRAN;
UPDATE v SET v.Status = b.Status, v.UpdatedAt = b.UpdatedAt FROM HR.tbl_Vacations v JOIN HR.tbl_Vacations_bak_20261127 b ON b.VacationID = v.VacationID WHERE v.Status <> b.Status;
COMMIT TRAN; PRINT 'REVERSIÓN APLICADA.';
