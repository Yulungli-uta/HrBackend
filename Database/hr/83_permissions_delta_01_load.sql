/* =====================================================================
   83_permissions_delta_01_load.sql  (PASO 2 — carga al DESTINO)
   Carga a HR.tbl_Permissions / HR.tbl_Vacations los permisos y vacaciones aprobados del legado (bdestadistico) que aún no están. SOLO INSERT.
   Idempotente: un día ya cubierto por un permiso de día completo, una vacación vigente o un bloque migrado NO se vuelve a cargar.
   Reglas (las de la migración 2026-11-05 + el regrupado):
     - cédula -> empleado único (sin empleado o ambigua: se omite y se informa);
     - DÍA COMPLETO (dias=1): solo los días NO cubiertos; se agrupan por empleado en bloques de días consecutivos (los fines de semana y feriados de HR.tbl_Holidays
       puentean: entre dos días del bloque no puede haber un día hábil intermedio). Bloque de hasta 5 días hábiles -> UN permiso tipo 4 "Asuntos personales"
       (Inicio 00:00 del primer día, Fin 23:59:59 del último, HourTaken = 480 x filas del bloque, ChargedToVacation = 1, Aprobado). Más de 5 días hábiles ->
       UNA vacación (días calendario, estado según la fecha). Un bloque sin ningún día hábil (solo fin de semana/feriado) no se carga.
     - POR HORAS (dias NULL): un permiso tipo 4 por fila (Inicio = fecha + hora_ing, Fin = fecha + horas_sal, HourTaken = horas x 60 + minutos), si no existe ya uno
       con el mismo empleado, inicio y fin.
     - Marca de los permisos: '[MIG-EST] Migrado de bdestadistico.vw_permisos_aprobados_vacaciones'. Aprobador NULL. Los saldos NO se tocan.
     - Las filas nuevas nacen sin marcador de asistencia (AttendanceProcessed NULL): el reproceso las toma (o reprocese el rango desde Tareas Programadas).
   Uso (sqlcmd -I, en el DESTINO):
     sqlcmd -S <destino> -d dbutasystem -C -b -I -v Commit=0 StagingFile=<ruta>\permissions_staging_<fecha>.sql ExcludeFrom=none ExcludeTo=none -i 83_permissions_delta_01_load.sql
     Commit=0 simula y revierte; Commit=1 inserta. ExcludeFrom/ExcludeTo (yyyy-mm-dd, o 'none'): excluye del día completo un período entero (p. ej. el receso institucional
     2026-07-13..2026-07-24 mientras se define con RR.HH. el plan masivo de vacaciones). Reversión: 83_permissions_delta_99_rollback.sql con la marca de lote que imprime este script.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50831, 'Commit debe ser 0 o 1.', 1;

CREATE TABLE #src (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL, FechaD DATE NOT NULL, FechaH DATE NULL, HoraIng TIME(0) NULL, HoraSal TIME(0) NULL, Dias INT NULL, Horas INT NULL, Minutos INT NULL);
:r $(StagingFile)

DECLARE @srcRows INT = (SELECT COUNT(*) FROM #src);
IF @srcRows = 0 THROW 50832, 'El archivo del origen está vacío: no se hace nada.', 1;

DECLARE @marker NVARCHAR(200) = N'[MIG-EST] Migrado de bdestadistico.vw_permisos_aprobados_vacaciones';
DECLARE @workMin INT = ISNULL((SELECT TOP 1 TRY_CAST(Pvalues AS INT) FROM HR.tbl_Parameters WHERE name = 'WORK_MINUTES_PER_DAY' AND IsActive = 1), 480);
DECLARE @today DATE = CAST(SYSDATETIME() AS DATE);

BEGIN TRY
    BEGIN TRAN;

    -- 1) empleado único por cédula
    CREATE TABLE #emp (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, EmployeeID INT NOT NULL, IsActive BIT NOT NULL);
    INSERT #emp SELECT s.Cedula, MIN(e.EmployeeID), MIN(CAST(e.IsActive AS INT))
    FROM (SELECT DISTINCT Cedula FROM #src) s
    JOIN HR.tbl_People p ON p.IDCard COLLATE DATABASE_DEFAULT = s.Cedula
    JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID AND e.IsDeleted = 0
    GROUP BY s.Cedula HAVING COUNT(DISTINCT e.EmployeeID) = 1;
    DECLARE @people INT = (SELECT COUNT(DISTINCT Cedula) FROM #src), @mapped INT = (SELECT COUNT(*) FROM #emp);

    -- 2) calendario con día hábil (no sábado/domingo ni feriado activo)
    DECLARE @minD DATE = (SELECT MIN(FechaD) FROM #src), @maxD DATE = (SELECT MAX(ISNULL(FechaH, FechaD)) FROM #src);
    CREATE TABLE #cal (D DATE NOT NULL PRIMARY KEY, IsWork BIT NOT NULL);
    ;WITH n AS (SELECT TOP (DATEDIFF(DAY, @minD, @maxD) + 1) ROW_NUMBER() OVER (ORDER BY (SELECT 1)) - 1 AS i FROM sys.all_objects a CROSS JOIN sys.all_objects b)
    INSERT #cal (D, IsWork)
    SELECT DATEADD(DAY, i, @minD),
           CASE WHEN DATENAME(WEEKDAY, DATEADD(DAY, i, @minD)) IN (N'Saturday', N'Sunday', N'sábado', N'domingo')
                  OR EXISTS (SELECT 1 FROM HR.tbl_Holidays h WHERE h.IsActive = 1 AND CAST(h.HolidayDate AS DATE) = DATEADD(DAY, i, @minD)) THEN 0 ELSE 1 END
    FROM n;

    -- 3) DÍA COMPLETO: días del origen aún NO cubiertos
    SELECT DISTINCT m.EmployeeID, s.FechaD AS D
    INTO #fd
    FROM #src s JOIN #emp m ON m.Cedula = s.Cedula
    WHERE s.Dias = 1 AND (s.FechaH IS NULL OR s.FechaH = s.FechaD)
      AND NOT EXISTS (SELECT 1 FROM HR.tbl_Permissions p WHERE p.EmployeeID = m.EmployeeID AND p.Status = 'Approved' AND ISNULL(p.HourTaken, 0) >= @workMin
                        AND CAST(p.StartDate AS DATE) <= s.FechaD AND CAST(p.EndDate AS DATE) >= s.FechaD)
      AND NOT EXISTS (SELECT 1 FROM HR.tbl_Vacations v WHERE v.EmployeeID = m.EmployeeID AND v.IsDeleted = 0 AND v.Status IN ('Planned','Approved','InProgress','Completed')
                        AND v.StartDate <= s.FechaD AND v.EndDate >= s.FechaD);
    DECLARE @exF DATE = TRY_CAST('$(ExcludeFrom)' AS DATE), @exT DATE = TRY_CAST('$(ExcludeTo)' AS DATE);
    DELETE FROM #fd WHERE @exF IS NOT NULL AND @exT IS NOT NULL AND D BETWEEN @exF AND @exT;
    DECLARE @fdExcluded INT = @@ROWCOUNT;
    DECLARE @fdTotal INT = (SELECT COUNT(DISTINCT m.EmployeeID * 100000 + DATEDIFF(DAY, '20240101', s.FechaD)) FROM #src s JOIN #emp m ON m.Cedula = s.Cedula WHERE s.Dias = 1 AND (s.FechaH IS NULL OR s.FechaH = s.FechaD));
    DECLARE @fdNew INT = (SELECT COUNT(*) FROM #fd);

    -- bloques: un día continúa el bloque si NO hay un día hábil entre el anterior y él
    SELECT f.EmployeeID, f.D, c.IsWork, LAG(f.D) OVER (PARTITION BY f.EmployeeID ORDER BY f.D) AS PrevD
    INTO #fd1 FROM #fd f JOIN #cal c ON c.D = f.D;
    SELECT x.EmployeeID, x.D, x.IsWork,
           SUM(CASE WHEN x.PrevD IS NULL OR EXISTS (SELECT 1 FROM #cal k WHERE k.D > x.PrevD AND k.D < x.D AND k.IsWork = 1) THEN 1 ELSE 0 END)
               OVER (PARTITION BY x.EmployeeID ORDER BY x.D ROWS UNBOUNDED PRECEDING) AS BlockNo
    INTO #fdb FROM #fd1 x;
    SELECT EmployeeID, BlockNo, MIN(D) AS StartD, MAX(D) AS EndD, COUNT(*) AS Rows_, SUM(CAST(IsWork AS INT)) AS WorkDays
    INTO #blocks FROM #fdb GROUP BY EmployeeID, BlockNo;

    DECLARE @blkNoWork INT = (SELECT COUNT(*) FROM #blocks WHERE WorkDays = 0);
    DECLARE @blkPerm INT = (SELECT COUNT(*) FROM #blocks WHERE WorkDays BETWEEN 1 AND 5), @blkVac INT = (SELECT COUNT(*) FROM #blocks WHERE WorkDays > 5);
    DECLARE @rowsInPerm INT = ISNULL((SELECT SUM(Rows_) FROM #blocks WHERE WorkDays BETWEEN 1 AND 5), 0);

    -- 4) POR HORAS
    SELECT m.EmployeeID, m.IsActive, DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), s.HoraIng), CAST(s.FechaD AS DATETIME2(0))) AS StartDT,
           DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), s.HoraSal), CAST(s.FechaD AS DATETIME2(0))) AS EndDT,
           ISNULL(NULLIF(ISNULL(s.Horas, 0) * 60 + ISNULL(s.Minutos, 0), 0), DATEDIFF(MINUTE, s.HoraIng, s.HoraSal)) AS Mins
    INTO #hr0 FROM #src s JOIN #emp m ON m.Cedula = s.Cedula
    WHERE s.Dias IS NULL AND s.HoraIng IS NOT NULL AND s.HoraSal IS NOT NULL;
    SELECT DISTINCT EmployeeID, StartDT, EndDT, Mins INTO #hr FROM #hr0 WHERE EndDT > StartDT AND Mins BETWEEN 1 AND @workMin - 1;
    DECLARE @hrInvalid INT = (SELECT COUNT(*) FROM #hr0) - (SELECT COUNT(*) FROM (SELECT DISTINCT EmployeeID, StartDT, EndDT, Mins FROM #hr0 WHERE EndDT > StartDT AND Mins BETWEEN 1 AND @workMin - 1) z);
    -- ya existe (mismo horario) o solapa en horario con un permiso vigente/pendiente del mismo empleado: no se carga (evita duplicar con permisos nativos o con otro fin)
    DELETE h FROM #hr h WHERE EXISTS (SELECT 1 FROM HR.tbl_Permissions p WHERE p.EmployeeID = h.EmployeeID AND p.Status IN ('Approved','Pending') AND p.StartDate < h.EndDT AND p.EndDate > h.StartDT);
    DECLARE @hrNew INT = (SELECT COUNT(*) FROM #hr);

    -- 5) informe antes de insertar
    SELECT N'cédulas en el origen' AS concepto, @people AS cantidad UNION ALL SELECT N'con empleado único', @mapped UNION ALL
    SELECT N'días completos en el origen (empleado-día)', @fdTotal UNION ALL SELECT N'días completos aún NO cubiertos (sin los excluidos)', @fdNew UNION ALL SELECT N'días excluidos por ExcludeFrom/ExcludeTo', @fdExcluded UNION ALL
    SELECT N'bloques -> permisos (hasta 5 días hábiles)', @blkPerm UNION ALL SELECT N'bloques -> vacaciones (más de 5 días hábiles)', @blkVac UNION ALL
    SELECT N'bloques sin día hábil (no se cargan)', @blkNoWork UNION ALL SELECT N'permisos por horas nuevos', @hrNew UNION ALL SELECT N'permisos por horas inválidos (se omiten)', @hrInvalid;
    SELECT TOP (15) CONVERT(VARCHAR(7), StartD, 120) AS mes, COUNT(*) AS bloques FROM #blocks WHERE WorkDays > 0 GROUP BY CONVERT(VARCHAR(7), StartD, 120) ORDER BY 1;

    -- 6) huellas de lo existente
    DECLARE @permBefore INT = (SELECT COUNT(*) FROM HR.tbl_Permissions), @vacBefore INT = (SELECT COUNT(*) FROM HR.tbl_Vacations);
    DECLARE @oldPermSum BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PermissionID, EmployeeID, PermissionTypeID, StartDate, EndDate, Status, HourTaken)) FROM HR.tbl_Permissions);
    DECLARE @oldVacSum BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(VacationID, EmployeeID, StartDate, EndDate, Status, IsDeleted)) FROM HR.tbl_Vacations);

    -- 7) inserción
    DECLARE @batch DATETIME2(7) = SYSDATETIME();
    INSERT HR.tbl_Permissions (EmployeeID, PermissionTypeID, StartDate, EndDate, ChargedToVacation, HourTaken, ApprovedBy, ApprovedAt, Justification, CreatedAt, Status)
    SELECT b.EmployeeID, 4, CAST(b.StartD AS DATETIME2(7)), DATEADD(SECOND, 86399, CAST(b.EndD AS DATETIME2(7))), 1, CAST(@workMin * b.Rows_ AS DECIMAL(9,2)), NULL, @batch, @marker, @batch, 'Approved'
    FROM #blocks b WHERE b.WorkDays BETWEEN 1 AND 5;
    DECLARE @insPermBlocks INT = @@ROWCOUNT;
    INSERT HR.tbl_Permissions (EmployeeID, PermissionTypeID, StartDate, EndDate, ChargedToVacation, HourTaken, ApprovedBy, ApprovedAt, Justification, CreatedAt, Status)
    SELECT h.EmployeeID, 4, h.StartDT, h.EndDT, 1, CAST(h.Mins AS DECIMAL(9,2)), NULL, @batch, @marker, @batch, 'Approved' FROM #hr h;
    DECLARE @insPermHours INT = @@ROWCOUNT;
    INSERT HR.tbl_Vacations (EmployeeID, StartDate, EndDate, DaysGranted, DaysTaken, Status, CreatedAt, ApprovedAt, IsDeleted)
    SELECT b.EmployeeID, b.StartD, b.EndD, DATEDIFF(DAY, b.StartD, b.EndD) + 1, DATEDIFF(DAY, b.StartD, b.EndD) + 1,
           CASE WHEN b.EndD < @today THEN 'Completed' WHEN b.StartD <= @today THEN 'InProgress' ELSE 'Approved' END, @batch, @batch, 0
    FROM #blocks b WHERE b.WorkDays > 5;
    DECLARE @insVac INT = @@ROWCOUNT;

    -- 8) verificaciones
    DECLARE @oldPermAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PermissionID, EmployeeID, PermissionTypeID, StartDate, EndDate, Status, HourTaken)) FROM HR.tbl_Permissions WHERE CreatedAt <> @batch);
    DECLARE @oldVacAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(VacationID, EmployeeID, StartDate, EndDate, Status, IsDeleted)) FROM HR.tbl_Vacations WHERE CreatedAt <> @batch);
    DECLARE @overlap INT = (SELECT COUNT(*) FROM HR.tbl_Permissions n WHERE n.CreatedAt = @batch AND n.HourTaken >= @workMin AND (
            EXISTS (SELECT 1 FROM HR.tbl_Permissions o WHERE o.EmployeeID = n.EmployeeID AND o.CreatedAt <> @batch AND o.Status = 'Approved' AND ISNULL(o.HourTaken, 0) >= @workMin AND o.StartDate <= n.EndDate AND o.EndDate >= n.StartDate)
         OR EXISTS (SELECT 1 FROM HR.tbl_Vacations v WHERE v.EmployeeID = n.EmployeeID AND v.IsDeleted = 0 AND v.CreatedAt <> @batch AND v.Status IN ('Planned','Approved','InProgress','Completed') AND CAST(v.StartDate AS DATETIME2) <= n.EndDate AND DATEADD(DAY, 1, CAST(v.EndDate AS DATETIME2)) > n.StartDate)));
    DECLARE @minutesBlocks DECIMAL(18,2) = ISNULL((SELECT SUM(HourTaken) FROM HR.tbl_Permissions WHERE CreatedAt = @batch AND HourTaken >= @workMin), 0);
    DECLARE @invalidDates INT = (SELECT COUNT(*) FROM HR.tbl_Permissions WHERE CreatedAt = @batch AND EndDate < StartDate) + (SELECT COUNT(*) FROM HR.tbl_Vacations WHERE CreatedAt = @batch AND EndDate < StartDate);

    DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(170), ok BIT, detalle NVARCHAR(200));
    INSERT @checks (prueba, ok, detalle) VALUES
     (N'Permisos de bloque insertados = bloques planificados',        IIF(@insPermBlocks = @blkPerm, 1, 0), CONCAT(@insPermBlocks, N' / ', @blkPerm)),
     (N'Permisos por horas insertados = planificados',                IIF(@insPermHours = @hrNew, 1, 0), CONCAT(@insPermHours, N' / ', @hrNew)),
     (N'Vacaciones insertadas = bloques planificados',                IIF(@insVac = @blkVac, 1, 0), CONCAT(@insVac, N' / ', @blkVac)),
     (N'Minutos de los bloques = 480 x filas del bloque',            IIF(@minutesBlocks = CAST(@workMin * @rowsInPerm AS DECIMAL(18,2)), 1, 0), CONCAT(@minutesBlocks, N' / ', @workMin * @rowsInPerm)),
     (N'Permisos existentes intactos (huella)',                       IIF(ISNULL(@oldPermSum, 0) = ISNULL(@oldPermAfter, 0), 1, 0), CONCAT(@oldPermSum, N' / ', @oldPermAfter)),
     (N'Vacaciones existentes intactas (huella)',                     IIF(ISNULL(@oldVacSum, 0) = ISNULL(@oldVacAfter, 0), 1, 0), CONCAT(@oldVacSum, N' / ', @oldVacAfter)),
     (N'Sin traslape de los bloques nuevos con permisos/vacaciones existentes', IIF(@overlap = 0, 1, 0), CONCAT(@overlap, N' traslapes')),
     (N'Sin fechas invertidas',                                       IIF(@invalidDates = 0, 1, 0), CONCAT(@invalidDates, N' filas'));
    SELECT n, prueba, ok, detalle FROM @checks;
    SELECT @batch AS marca_de_lote, @insPermBlocks AS permisos_bloque, @insPermHours AS permisos_horas, @insVac AS vacaciones;
    IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50833, 'Una verificación falló: todo revertido.', 1; END

    IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT CONCAT('APLICADO. Marca de lote (para revertir): ', CONVERT(VARCHAR(40), @batch, 121), ' | permisos: ', @insPermBlocks + @insPermHours, ' | vacaciones: ', @insVac); END
    ELSE BEGIN ROLLBACK TRAN; PRINT CONCAT('SIMULACIÓN: todo revertido (Commit=0). Se insertarían ', @insPermBlocks + @insPermHours, ' permisos y ', @insVac, ' vacaciones.'); END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    THROW;
END CATCH
