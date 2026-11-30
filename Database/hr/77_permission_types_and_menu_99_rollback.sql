/* Reversión del 77: reactiva los tipos 2, 3 y 5 (el 5 estaba inactivo desde antes: se deja inactivo), el 8, y vuelve a mostrar el menú 65. Uso (sqlcmd -I). */
SET NOCOUNT ON;
UPDATE HR.tbl_PermissionTypes SET IsActive = 1 WHERE TypeID IN (2, 3, 8);
UPDATE auth.tbl_MenuItems SET IsVisible = 1 WHERE Id = 65;
PRINT 'REVERSIÓN APLICADA (Chequeo Medico (5) ya estaba inactivo antes del script 77).';
