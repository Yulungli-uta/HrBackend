# Runbook: picadas, permisos y limpieza de asistencia (scripts 81, 82 y 83)

Todo viene **preparado y simulado, sin aplicar**. Cada script tiene `Commit=0` (simula y revierte) y `Commit=1` (aplica). Los archivos con cédulas y los respaldos se
guardan **fuera del repositorio** (carpeta de respaldos), nunca como tablas de respaldo en la BD.

## Orden obligatorio
1. **Picadas (82)** — el cruce marca ausencia a ~540 empleados porque faltan las picadas del biométrico desde noviembre.
   1. Extraer del origen (solo lectura): `82_punches_delta_00_extract_source.sql` (`-v FromDate=2026-11-01`) → archivo de staging.
   2. Simular: `82_punches_delta_01_load.sql` con `Commit=0 StagingFile=<archivo>`.
   3. Aplicar con `Commit=1` y **anotar la marca de lote** que imprime. Reversión exacta: `82_punches_delta_99_rollback.sql` (`BatchCreatedAt`, `ExpectedRows`).
2. **Permisos y vacaciones (83)**
   1. Extraer: `83_permissions_delta_00_extract_source.sql` (`-v FromDate=2025-01-01`).
   2. Simular y revisar el informe: `83_permissions_delta_01_load.sql` (`ExcludeFrom/ExcludeTo` para dejar fuera el receso institucional 2026-07-13..24 hasta definirlo con RR.HH.).
   3. Aplicar con `Commit=1`; anotar la marca de lote. Reversión: `83_permissions_delta_99_rollback.sql`.
3. **Reprocesar la asistencia** del rango cargado (Tareas Programadas → Cruce de picadas → Ejecución manual, por semanas; o el reproceso automático con `ATT_REPROCESS_MODE=ON`).
4. **Limpieza (81)** — solo con las picadas ya al día:
   1. Paso 0 (respaldo en archivo): `81_attendance_cleanup_00_export_backup.sql` → anotar `ExpectedDelete`/`ExpectedFix` de la primera línea.
   2. Simular: `81_attendance_cleanup_01_apply.sql` (`Commit=0`, `MinPunchDate=<última fecha de picadas del origen>`, `SkipPunchGuard=0`).
   3. Aplicar con `Commit=1` y las mismas cifras esperadas. Reversión: el archivo generado en el paso 0.

## Cifras de la simulación (2026-12-01)
- **82:** 32.746 picadas por insertar (598 personas, 3-nov a 30-nov); 74 excluidas por la regla web (5 personas); 176 ya existían; 0 duplicados nuevos; 121 eventos son de 2 empleados inactivos.
- **83:** 470 días completos aún no cubiertos (859 más del receso 13–24 jul quedarían fuera) → 250 permisos de bloque + 14 vacaciones; 631 permisos por horas nuevos (145 inválidos omitidos).
- **81:** 6.960 filas de 28 empleados inactivos (sin efecto, posteriores a su última picada) y 1.086 filas con ausencia y 0 requerido por corregir; reversión probada exacta.

## Cuidados
- El origen de picadas (`bdControlAcceso`) **dejó de actualizarse el 2026-11-30 a las 08:44** (ese día solo trae 9 eventos): hasta que se reanude, las picadas del 30-nov en adelante no existen en ningún lado.
- Los permisos/vacaciones nuevos nacen sin marcador de asistencia: el reproceso los toma o se reprocesa el rango a mano. Los saldos **no** se tocan.
- Faltan feriados de diciembre 2026 en adelante en `HR.tbl_Holidays` (RR.HH. debe cargarlos antes de reprocesar diciembre).
- Los 85 bloques del receso institucional (13–24 de julio) están relacionados con el plan masivo de vacaciones y con los saldos que se validan con RR.HH.: no cargarlos todavía.
