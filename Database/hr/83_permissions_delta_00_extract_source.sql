/* =====================================================================
   83_permissions_delta_00_extract_source.sql  (PASO 1 — SOLO LECTURA sobre el ORIGEN)
   Extrae los permisos/vacaciones aprobados de bdestadistico.dbo.vw_permisos_aprobados_vacaciones (10.102.1.8) como sentencias INSERT para #src
   (la usa 83_permissions_delta_01_load.sql). Contiene CÉDULAS: guárdelo FUERA del repositorio. Se extrae desde 2025-01-01 y el destino deduplica por
   cobertura, así que repetirlo solo carga lo nuevo (la vista sigue creciendo e incluye fechas futuras).
   Columnas de la vista: fun_identificacion, fechad, fechah, hora_ing, horas_sal, dias, horas, minutos. dias=1: día completo; dias NULL: permiso por horas.
   Origen = SQL Server antiguo (sin STRING_AGG): se concatena con FOR XML PATH.
   Uso:  sqlcmd -S 10.102.1.8 -d bdestadistico -C -I -h -1 -y 0 -W -v FromDate=2025-01-01 -i 83_permissions_delta_00_extract_source.sql -o <carpeta>\permissions_staging_<fecha>.sql
   ===================================================================== */
SET NOCOUNT ON;
DECLARE @from DATE = TRY_CAST('$(FromDate)' AS DATE);
IF @from IS NULL THROW 50830, 'FromDate inválida (yyyy-mm-dd).', 1;

SELECT LTRIM(RTRIM(fun_identificacion)) AS Cedula, fechad, fechah, hora_ing, horas_sal, dias, horas, minutos,
       (ROW_NUMBER() OVER (ORDER BY fun_identificacion, fechad, hora_ing, horas_sal) - 1) / 1000 AS lote
INTO #n
FROM dbo.vw_permisos_aprobados_vacaciones
WHERE fechad >= @from AND fun_identificacion IS NOT NULL AND fechad IS NOT NULL;

SELECT N'-- Permisos/vacaciones del origen desde ' + CONVERT(NVARCHAR(10), @from, 23) + N' (' + CAST((SELECT COUNT(*) FROM #n) AS NVARCHAR(12)) + N' filas). Generado ' + CONVERT(NVARCHAR(19), GETDATE(), 120);

SELECT N'INSERT #src (Cedula, FechaD, FechaH, HoraIng, HoraSal, Dias, Horas, Minutos) VALUES '
     + STUFF((SELECT N',(''' + REPLACE(x.Cedula, '''', '''''') + N''',''' + CONVERT(NVARCHAR(10), x.fechad, 23) + N''','
                     + ISNULL(N'''' + CONVERT(NVARCHAR(10), x.fechah, 23) + N'''', N'NULL') + N','
                     + ISNULL(N'''' + CONVERT(NVARCHAR(8), x.hora_ing, 108) + N'''', N'NULL') + N','
                     + ISNULL(N'''' + CONVERT(NVARCHAR(8), x.horas_sal, 108) + N'''', N'NULL') + N','
                     + ISNULL(CAST(x.dias AS NVARCHAR(12)), N'NULL') + N',' + ISNULL(CAST(x.horas AS NVARCHAR(12)), N'NULL') + N',' + ISNULL(CAST(x.minutos AS NVARCHAR(12)), N'NULL') + N')'
              FROM #n x WHERE x.lote = g.lote ORDER BY x.Cedula, x.fechad, x.hora_ing, x.horas_sal
              FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 1, N'') + N';'
FROM (SELECT DISTINCT lote FROM #n) g
ORDER BY g.lote;
