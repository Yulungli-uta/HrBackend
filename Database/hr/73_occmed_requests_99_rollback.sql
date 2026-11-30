/* =====================================================================
   73_occmed_requests_99_rollback.sql
   Reversión de 73_occmed_requests_01_apply.sql: elimina la tabla de vínculos, el sinónimo, el tipo "Médico ocupacional" y los 5 parámetros OCC_MED_*.
   SEGURIDAD: si ya existen permisos del tipo "Médico ocupacional" o vínculos, aborta sin cambiar nada (hay que rechazarlos/retirarlos antes
   por el servicio de HR; borrarlos directamente dejaría la asistencia y los reportes sin trazabilidad).
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
DECLARE @typeId INT = (SELECT TOP 1 TypeID FROM HR.tbl_PermissionTypes WHERE Name = N'Médico ocupacional');
IF OBJECT_ID(N'HR.tbl_PermissionExternalLinks', N'U') IS NOT NULL AND EXISTS (SELECT 1 FROM HR.tbl_PermissionExternalLinks)
    THROW 50510, 'Hay vínculos creados: retire primero los permisos vinculados por el servicio de HR.', 1;
IF @typeId IS NOT NULL AND EXISTS (SELECT 1 FROM HR.tbl_Permissions WHERE PermissionTypeID = @typeId)
    THROW 50511, 'Hay permisos del tipo "Médico ocupacional": no se puede eliminar el tipo.', 1;
BEGIN TRAN;
IF OBJECT_ID(N'HR.tbl_PermissionExternalLinks', N'U') IS NOT NULL DROP TABLE HR.tbl_PermissionExternalLinks;
IF OBJECT_ID(N'HR.syn_ExtMedicalRequests') IS NOT NULL DROP SYNONYM HR.syn_ExtMedicalRequests;
IF @typeId IS NOT NULL DELETE FROM HR.tbl_PermissionTypes WHERE TypeID = @typeId;
DELETE FROM HR.tbl_Parameters WHERE name LIKE N'OCC[_]MED[_]%';
COMMIT TRAN; PRINT 'REVERSIÓN APLICADA.';
