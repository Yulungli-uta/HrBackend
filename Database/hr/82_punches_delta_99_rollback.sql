/* =====================================================================
   82_punches_delta_99_rollback.sql
   Revierte EXACTAMENTE un lote de la carga 82: borra las picadas con CreatedAt = marca de lote, DeviceID NULL.
   Uso (sqlcmd -I):  -v BatchCreatedAt="2026-12-01 10:30:00.123" -v ExpectedRows=<filas del lote>
   Aborta si la cantidad no coincide con ExpectedRows (evita borrar de más).
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
DECLARE @b DATETIME2(3) = TRY_CAST('$(BatchCreatedAt)' AS DATETIME2(3));
DECLARE @exp INT = TRY_CAST('$(ExpectedRows)' AS INT);
IF @b IS NULL OR @exp IS NULL OR @exp <= 0 THROW 50824, 'BatchCreatedAt y ExpectedRows son obligatorios.', 1;
BEGIN TRAN;
DECLARE @n INT = (SELECT COUNT(*) FROM HR.tbl_AttendancePunches WHERE CAST(CreatedAt AS DATETIME2(3)) = @b AND DeviceID IS NULL);
IF @n <> @exp BEGIN ROLLBACK TRAN; THROW 50825, 'La cantidad de picadas del lote no coincide con ExpectedRows: no se borra nada.', 1; END
DELETE FROM HR.tbl_AttendancePunches WHERE CAST(CreatedAt AS DATETIME2(3)) = @b AND DeviceID IS NULL;
PRINT CONCAT('Picadas borradas: ', @@ROWCOUNT);
COMMIT TRAN;
