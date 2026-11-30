/* =====================================================================
   77_permission_types_and_menu_01_apply.sql
   1) Tipos de permiso: quedan activos solo "Calamidad Domestica" (1) y "Asuntos personales" (4); se inactivan Paternidad (2), Enfermedad (3),
      Chequeo Medico (5) y Médico ocupacional (8). Inactivar solo deja de ofrecerlos al crear: los permisos ya existentes y su efecto en la asistencia no cambian
      (el cruce no filtra por HR.tbl_PermissionTypes.IsActive).
   2) Menú: se oculta (IsVisible = 0) "Permiso Médico" (auth.tbl_MenuItems Id 65, /ApprovalsMedicalPermissions, pantalla retirada). No se borra.
   Uso (sqlcmd -I):  -v Commit=0 simula y revierte;  -v Commit=1 aplica. Reversión: 77_permission_types_and_menu_99_rollback.sql
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50770, 'Commit debe ser 0 o 1.', 1;
BEGIN TRY
BEGIN TRAN;
UPDATE HR.tbl_PermissionTypes SET IsActive = 0 WHERE TypeID IN (2, 3, 5, 8) AND IsActive = 1;
DECLARE @types INT = @@ROWCOUNT;
UPDATE HR.tbl_PermissionTypes SET IsActive = 1 WHERE TypeID IN (1, 4) AND IsActive = 0;
UPDATE auth.tbl_MenuItems SET IsVisible = 0 WHERE Id = 65 AND Url = N'/ApprovalsMedicalPermissions' AND IsVisible = 1;
DECLARE @menu INT = @@ROWCOUNT;

SELECT TypeID, Name, IsActive FROM HR.tbl_PermissionTypes ORDER BY TypeID;
SELECT Id, Name, Url, IsVisible FROM auth.tbl_MenuItems WHERE Id = 65;
IF (SELECT COUNT(*) FROM HR.tbl_PermissionTypes WHERE IsActive = 1) <> 2
   OR EXISTS (SELECT 1 FROM HR.tbl_PermissionTypes WHERE TypeID IN (1,4) AND IsActive = 0)
   OR (SELECT IsVisible FROM auth.tbl_MenuItems WHERE Id = 65) <> 0
BEGIN ROLLBACK TRAN; THROW 50771, 'Verificación fallida: revertido.', 1; END
PRINT CONCAT('Tipos inactivados: ', @types, '; menú ocultado: ', @menu);
IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    THROW;
END CATCH
