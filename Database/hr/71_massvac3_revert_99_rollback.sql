/* =====================================================================
   71_massvac3_revert_99_rollback.sql
   Deshace 71_massvac3_revert_01_apply.sql: quita lo acreditado por los movimientos 'MASSVAC_3_REVERSAL' y los borra.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF NOT EXISTS (SELECT 1 FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'MASSVAC_3_REVERSAL') THROW 50375, 'No hay reversión que deshacer.', 1;
BEGIN TRAN;
UPDATE b SET b.VacationAvailableMin = b.VacationAvailableMin + m.DeltaVacationMin, b.LastUpdated = SYSDATETIME()
FROM HR.tbl_TimeBalances b JOIN HR.tbl_TimeBalanceMovements m ON m.EmployeeID = b.EmployeeID AND m.LaborRegimeId = b.LaborRegimeId AND m.SourceModule = N'MASSVAC_3_REVERSAL';
DELETE FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'MASSVAC_3_REVERSAL';
COMMIT TRAN; PRINT 'REVERSIÓN DE LA REVERSIÓN APLICADA.';
