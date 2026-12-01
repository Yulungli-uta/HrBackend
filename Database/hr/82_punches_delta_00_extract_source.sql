/* =====================================================================
   82_punches_delta_00_extract_source.sql  (PASO 1 — SOLO LECTURA sobre el ORIGEN)
   Extrae los eventos (Entrada/Salida) de las picadas del biométrico desde 10.102.1.8 / bdControlAcceso / dbo.registros_asistencias y los deja como
   sentencias INSERT para una tabla temporal #src (la usa 82_punches_delta_01_load.sql). El archivo resultante lleva CÉDULAS: guárdelo FUERA del repositorio.
   Origen: una fila por persona y día; 4 jornadas en columnas (fecha_*_reas con registro_*='1'). Una fila se ACTUALIZA durante el día (las salidas se llenan
   después), por eso se extrae desde una fecha anterior y el destino deduplica por clave (EmployeeID, PunchTime, PunchType).
   El origen es un SQL Server antiguo (sin STRING_AGG): se concatena con FOR XML PATH.
   Uso:  sqlcmd -S 10.102.1.8 -d bdControlAcceso -C -I -h -1 -y 0 -W -v FromDate=2026-11-01 -i 82_punches_delta_00_extract_source.sql -o <carpeta>\punches_staging_<fecha>.sql
   ===================================================================== */
SET NOCOUNT ON;
DECLARE @from DATE = TRY_CAST('$(FromDate)' AS DATE);
IF @from IS NULL THROW 50820, 'FromDate inválida (yyyy-mm-dd).', 1;

;WITH ev AS (
    SELECT DISTINCT LTRIM(RTRIM(r.identificacion_func_reas)) AS Cedula, CAST(v.dt AS DATETIME2(3)) AS PunchTime, v.tp AS PunchType
    FROM dbo.registros_asistencias r
    CROSS APPLY (VALUES
        (r.fecha_entrada_man_reas,   'In',  r.registro_entrada_man_reas),
        (r.fecha_salida_man_reas,    'Out', r.registro_salida_man_reas),
        (r.fecha_entrada_tarde_reas, 'In',  r.registro_entrada_tarde_reas),
        (r.fecha_salida_tarde_reas,  'Out', r.registro_salida_tarde_reas),
        (r.fecha_entrada_3_reas,     'In',  r.registro_entrada_3_reas),
        (r.fecha_salida_3_reas,      'Out', r.registro_salida_3_reas),
        (r.fecha_entrada_4_reas,     'In',  r.registro_entrada_4_reas),
        (r.fecha_salida_4_reas,      'Out', r.registro_salida_4_reas)
    ) v (dt, tp, reg)
    WHERE r.fecha_reas >= @from AND v.reg = '1' AND v.dt IS NOT NULL AND r.identificacion_func_reas IS NOT NULL
)
SELECT Cedula, PunchTime, PunchType, (ROW_NUMBER() OVER (ORDER BY Cedula, PunchTime, PunchType) - 1) / 1000 AS lote
INTO #n FROM ev;

SELECT N'-- Eventos del origen desde ' + CONVERT(NVARCHAR(10), @from, 23) + N' (' + CAST((SELECT COUNT(*) FROM #n) AS NVARCHAR(12)) + N' eventos). Generado ' + CONVERT(NVARCHAR(19), GETDATE(), 120);

SELECT N'INSERT #src (Cedula, PunchTime, PunchType) VALUES '
     + STUFF((SELECT N',(''' + REPLACE(x.Cedula, '''', '''''') + N''',''' + CONVERT(NVARCHAR(30), x.PunchTime, 121) + N''',''' + x.PunchType + N''')'
              FROM #n x WHERE x.lote = g.lote ORDER BY x.Cedula, x.PunchTime, x.PunchType
              FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 1, N'') + N';'
FROM (SELECT DISTINCT lote FROM #n) g
ORDER BY g.lote;
