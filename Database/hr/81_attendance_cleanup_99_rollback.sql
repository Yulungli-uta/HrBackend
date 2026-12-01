/* =====================================================================
   81_attendance_cleanup_99_rollback.sql
   La reversión del 81 NO está en el repositorio: se genera como ARCHIVO con 81_attendance_cleanup_00_export_backup.sql (paso 0) justo antes de aplicar,
   porque contiene los datos de las filas que se borran. Ese archivo se guarda fuera del repositorio (carpeta de respaldos) y se ejecuta con sqlcmd -I.
   Probado: borrar + restaurar desde ese archivo deja las filas idénticas (huella igual) dentro de una transacción revertida.
   ===================================================================== */
PRINT 'Ejecute el archivo 81_attendance_cleanup_99_rollback_<fecha>.sql generado por el paso 0.';
