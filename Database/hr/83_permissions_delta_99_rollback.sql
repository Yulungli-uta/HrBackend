/* =====================================================================
   83_permissions_delta_99_rollback.sql
   Revierte EXACTAMENTE un lote de la carga 83: borra los permisos (CreatedAt = marca de lote y marca [MIG-EST]) y las vacaciones (CreatedAt = marca de lote,
   sin aprobador ni creador) de ese lote. Los saldos no se tocaron al cargar, así que no hay nada que devolver.
   Uso (sqlcmd -I):  -v BatchCreatedAt="2026-12-01 10:30:00.1234567" -v ExpectedPermissions=<n> -v ExpectedVacations=<n>
   Aborta si las cantidades no coinciden (evita borrar de más).
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
DECLARE @b DATETIME2(7) = TRY_CAST('$(BatchCreatedAt)' AS DATETIME2(7));
DECLARE @ep INT = TRY_CAST('$(ExpectedPermissions)' AS INT), @ev INT = TRY_CAST('$(ExpectedVacations)' AS INT);
IF @b IS NULL OR @ep IS NULL OR @ev IS NULL THROW 50834, 'BatchCreatedAt, ExpectedPermissions y ExpectedVacations son obligatorios.', 1;
BEGIN TRAN;
DECLARE @np INT = (SELECT COUNT(*) FROM HR.tbl_Permissions WHERE CreatedAt = @b AND Justification LIKE N'[[]MIG-EST]%');
DECLARE @nv INT = (SELECT COUNT(*) FROM HR.tbl_Vacations WHERE CreatedAt = @b AND ApprovedBy IS NULL AND CreatedBy IS NULL);
IF @np <> @ep OR @nv <> @ev BEGIN ROLLBACK TRAN; THROW 50835, 'Las cantidades del lote no coinciden con lo esperado: no se borra nada.', 1; END
DELETE FROM HR.tbl_Permissions WHERE CreatedAt = @b AND Justification LIKE N'[[]MIG-EST]%';
PRINT CONCAT('Permisos borrados: ', @@ROWCOUNT);
DELETE FROM HR.tbl_Vacations WHERE CreatedAt = @b AND ApprovedBy IS NULL AND CreatedBy IS NULL;
PRINT CONCAT('Vacaciones borradas: ', @@ROWCOUNT);
COMMIT TRAN;
