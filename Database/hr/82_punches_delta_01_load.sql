/* =====================================================================
   82_punches_delta_01_load.sql  (PASO 2 — carga al DESTINO)
   Carga a HR.tbl_AttendancePunches los eventos del biométrico que faltan. SOLO INSERT: nunca actualiza ni borra picadas existentes. Idempotente:
   repetirlo solo inserta lo nuevo (dedup por EmployeeID + PunchTime a datetime2(3) + PunchType).
   Reglas (las mismas de la migración del 2026-11-04):
     - cédula -> HR.tbl_People.IDCard -> HR.tbl_Employees (una sola coincidencia; ambigua o sin empleado = se omite y se informa);
     - personas que YA pican en el sistema (picadas WEB-MOBILE/WEB-DESKTOP): se migra solo lo ANTERIOR a su primer día web; las picadas web no se tocan;
     - las picadas nuevas quedan con DeviceID/Longitude/Latitude/IpAddress NULL y CreatedAt = marca del lote (para poder revertir exactamente ese lote).
   No activa empleados inactivos (se informa cuántos eventos corresponden a inactivos): con el script 80 un inactivo solo se procesa hasta su última picada.
   Uso (sqlcmd -I, ejecutar en el DESTINO):
     sqlcmd -S <destino> -d dbutasystem -C -b -I -v Commit=0 StagingFile=<ruta>\punches_staging_<fecha>.sql -i 82_punches_delta_01_load.sql
     Commit=0 simula y revierte; Commit=1 inserta. Reversión: 82_punches_delta_99_rollback.sql con la marca de lote que imprime este script.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50821, 'Commit debe ser 0 o 1.', 1;

CREATE TABLE #src (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL, PunchTime DATETIME2(3) NOT NULL, PunchType VARCHAR(3) NOT NULL);
:r $(StagingFile)

DECLARE @srcRows INT = (SELECT COUNT(*) FROM #src);
IF @srcRows = 0 THROW 50822, 'El archivo de picadas del origen está vacío: no se hace nada.', 1;
DECLARE @minSrc DATETIME2(3) = (SELECT MIN(PunchTime) FROM #src), @maxSrc DATETIME2(3) = (SELECT MAX(PunchTime) FROM #src);

BEGIN TRY
    BEGIN TRAN;

    -- 1) cédula -> empleado (solo coincidencias únicas)
    CREATE TABLE #emp (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, EmployeeID INT NOT NULL, IsActive BIT NOT NULL);
    INSERT #emp (Cedula, EmployeeID, IsActive)
    SELECT s.Cedula, MIN(e.EmployeeID), MIN(CAST(e.IsActive AS INT))
    FROM (SELECT DISTINCT Cedula FROM #src) s
    JOIN HR.tbl_People p ON p.IDCard COLLATE DATABASE_DEFAULT = s.Cedula
    JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID AND e.IsDeleted = 0
    GROUP BY s.Cedula HAVING COUNT(DISTINCT e.EmployeeID) = 1;
    DECLARE @ambiguous INT = (SELECT COUNT(*) FROM (SELECT s.Cedula FROM (SELECT DISTINCT Cedula FROM #src) s JOIN HR.tbl_People p ON p.IDCard COLLATE DATABASE_DEFAULT = s.Cedula
                                                     JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID AND e.IsDeleted = 0 GROUP BY s.Cedula HAVING COUNT(DISTINCT e.EmployeeID) > 1) a);

    -- 2) primer día con picada WEB por empleado
    SELECT EmployeeID, CAST(MIN(PunchTime) AS DATE) AS FirstWebDay INTO #fw
    FROM HR.tbl_AttendancePunches WHERE DeviceID LIKE 'WEB-%' GROUP BY EmployeeID;

    -- 3) clasificación de cada evento
    SELECT s.Cedula, s.PunchTime, s.PunchType, m.EmployeeID, m.IsActive,
           CASE WHEN m.EmployeeID IS NULL THEN 'sin_empleado_o_ambiguo'
                WHEN w.FirstWebDay IS NOT NULL AND s.PunchTime >= CAST(w.FirstWebDay AS DATETIME2(3)) THEN 'excluida_regla_web'
                WHEN EXISTS (SELECT 1 FROM HR.tbl_AttendancePunches p WHERE p.EmployeeID = m.EmployeeID AND p.PunchType = s.PunchType
                               AND p.PunchTime >= DATEADD(SECOND, -1, s.PunchTime) AND p.PunchTime <= DATEADD(SECOND, 1, s.PunchTime)
                               AND CAST(p.PunchTime AS DATETIME2(3)) = s.PunchTime) THEN 'ya_existe'
                ELSE 'insertar' END AS Cls
    INTO #cls
    FROM (SELECT DISTINCT Cedula, PunchTime, PunchType FROM #src) s
    LEFT JOIN #emp m ON m.Cedula = s.Cedula
    LEFT JOIN #fw w ON w.EmployeeID = m.EmployeeID;

    DECLARE @toInsert INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'insertar');
    SELECT Cls, COUNT(*) eventos, COUNT(DISTINCT Cedula) personas FROM #cls GROUP BY Cls ORDER BY Cls;
    SELECT CONVERT(VARCHAR(10), CAST(PunchTime AS DATE), 23) AS dia, COUNT(*) AS eventos_a_insertar FROM #cls WHERE Cls = 'insertar' GROUP BY CAST(PunchTime AS DATE) ORDER BY 1;
    DECLARE @toInsertInactive INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'insertar' AND IsActive = 0);
    DECLARE @inactivePeople INT = (SELECT COUNT(DISTINCT EmployeeID) FROM #cls WHERE Cls = 'insertar' AND IsActive = 0);

    -- 4) huellas de lo que no se debe tocar
    DECLARE @dupBefore INT = (SELECT COUNT(*) FROM (SELECT EmployeeID, CAST(PunchTime AS DATETIME2(3)) t, PunchType FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) GROUP BY EmployeeID, CAST(PunchTime AS DATETIME2(3)), PunchType HAVING COUNT(*) > 1) d);
    DECLARE @prevBefore INT = (SELECT COUNT(*) FROM HR.tbl_AttendancePunches);
    DECLARE @webBefore BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType, DeviceID)) FROM HR.tbl_AttendancePunches WHERE DeviceID LIKE 'WEB-%');
    DECLARE @oldBefore BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType)) FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc));

    -- 5) inserción
    DECLARE @batch DATETIME2(3) = CAST(SYSDATETIME() AS DATETIME2(3));
    INSERT HR.tbl_AttendancePunches (EmployeeID, PunchTime, PunchType, CreatedAt)
    SELECT EmployeeID, PunchTime, PunchType, @batch FROM #cls WHERE Cls = 'insertar';
    DECLARE @inserted INT = @@ROWCOUNT;

    DECLARE @dupAfter INT = (SELECT COUNT(*) FROM (SELECT EmployeeID, CAST(PunchTime AS DATETIME2(3)) t, PunchType FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) GROUP BY EmployeeID, CAST(PunchTime AS DATETIME2(3)), PunchType HAVING COUNT(*) > 1) d);
    DECLARE @prevAfter INT = (SELECT COUNT(*) FROM HR.tbl_AttendancePunches);
    DECLARE @webAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType, DeviceID)) FROM HR.tbl_AttendancePunches WHERE DeviceID LIKE 'WEB-%');
    DECLARE @oldAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType)) FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) AND CreatedAt <> @batch);
    DECLARE @oldBeforeCmp BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType)) FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) AND CreatedAt <> @batch);

    DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(170), ok BIT, detalle NVARCHAR(200));
    INSERT @checks (prueba, ok, detalle) VALUES
     (N'Eventos del origen leídos',                                               IIF(@srcRows > 0, 1, 0), CONCAT(@srcRows, N' eventos entre ', CONVERT(NVARCHAR(16), @minSrc, 120), N' y ', CONVERT(NVARCHAR(16), @maxSrc, 120))),
     (N'Insertados = clasificados como "insertar"',                               IIF(@inserted = @toInsert, 1, 0), CONCAT(@inserted, N' / ', @toInsert)),
     (N'Total de picadas = antes + insertadas',                                   IIF(@prevAfter = @prevBefore + @inserted, 1, 0), CONCAT(@prevBefore, N' -> ', @prevAfter)),
     (N'Sin nuevos duplicados (empleado, hora, tipo)',                            IIF(@dupAfter = @dupBefore, 1, 0), CONCAT(@dupBefore, N' antes / ', @dupAfter, N' después')),
     (N'Picadas WEB intactas',                                                    IIF(ISNULL(@webBefore, 0) = ISNULL(@webAfter, 0), 1, 0), CONCAT(@webBefore, N' / ', @webAfter)),
     (N'Picadas previas del período intactas (huella)',                           IIF(ISNULL(@oldBefore, 0) = ISNULL(@oldBeforeCmp, 0), 1, 0), CONCAT(@oldBefore, N' / ', @oldBeforeCmp));
    SELECT n, prueba, ok, detalle FROM @checks;
    SELECT @ambiguous AS cedulas_ambiguas, @toInsertInactive AS eventos_de_inactivos, @inactivePeople AS personas_inactivas, @batch AS marca_de_lote;
    IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50823, 'Una verificación falló: todo revertido.', 1; END

    IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT CONCAT('APLICADO. Marca de lote (para revertir): ', CONVERT(VARCHAR(30), @batch, 121), ' | filas: ', @inserted); END
    ELSE BEGIN ROLLBACK TRAN; PRINT CONCAT('SIMULACIÓN: todo revertido (Commit=0). Se insertarían ', @inserted, ' picadas.'); END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    THROW;
END CATCH
