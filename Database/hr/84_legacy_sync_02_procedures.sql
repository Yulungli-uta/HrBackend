/* =====================================================================
   84_legacy_sync_02_procedures.sql
   Sincronización CONTINUA con el sistema legado (picadas y permisos/vacaciones). Crea (CREATE OR ALTER, sin efecto sobre datos):
     HR.sp_SyncLegacyPunches (@FromDate, @Apply)  y  HR.sp_SyncLegacyLeaves (@FromDate, @Apply)
   Requiere los sinónimos de 84_legacy_sync_01_apply.sql. Es la versión por procedimiento de los scripts 82 y 83 (misma lógica y mismas reglas).
   Anti-duplicación (en ambos):
     - lectura del origen FUERA de la transacción (evita transacción distribuida) y reglas aplicadas DESPUÉS de tomar un candado exclusivo
       (sp_getapplock): dos ejecuciones simultáneas (tarea + ejecución manual) no pueden insertar lo mismo;
     - SOLO INSERT: nunca actualiza ni borra lo existente; lo ya cargado se reconoce y se omite, así que repetir es inocuo;
     - @Apply = 0 (modo sombra) hace todo dentro de una transacción y la revierte: informa qué haría.
   Picadas: clave (empleado, hora a milisegundos, tipo) + se omite también la que tenga otra picada del mismo tipo a ±120 s (cualquier origen: evita el
   doble registro por desfase de segundos con el sistema web); empleados que ya pican en el sistema solo se cargan hasta antes de su primer día web.
   Permisos/vacaciones: un día completo ya cubierto por un permiso aprobado de día completo o una vacación vigente no se vuelve a cargar; un permiso por
   horas que solape en horario con uno aprobado/pendiente del mismo empleado tampoco. Marca de los permisos: '[MIG-EST] ...'. Los saldos NO se tocan.
   @ToDate opcional (NULL = sin límite superior): permite sincronizar un rango de fechas elegido a mano.
   Devuelven un resumen (1 fila) y, las picadas, además las fechas afectadas por empleado (para reprocesar la asistencia).
   ===================================================================== */
GO
CREATE OR ALTER PROCEDURE HR.sp_SyncLegacyPunches
    @FromDate DATE,
    @Apply    BIT = 0,
    @ToDate   DATE = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @FromDate IS NULL THROW 50840, 'FromDate es obligatorio.', 1;

    CREATE TABLE #src (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL, PunchTime DATETIME2(3) NOT NULL, PunchType VARCHAR(3) NOT NULL);
    INSERT #src (Cedula, PunchTime, PunchType)
    SELECT DISTINCT LTRIM(RTRIM(r.identificacion_func_reas)) COLLATE DATABASE_DEFAULT, CAST(v.dt AS DATETIME2(3)), v.tp
    FROM HR.syn_LegacyAttendance r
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
    WHERE r.fecha_reas >= @FromDate AND (@ToDate IS NULL OR r.fecha_reas <= @ToDate) AND v.reg = '1' AND v.dt IS NOT NULL AND r.identificacion_func_reas IS NOT NULL;

    DECLARE @srcRows INT = (SELECT COUNT(*) FROM #src);
    IF @srcRows = 0
    BEGIN
        SELECT CAST('NO_SOURCE' AS VARCHAR(20)) AS Status, 0 AS SourceEvents, 0 AS ToInsert, 0 AS Inserted, 0 AS AlreadyExist, 0 AS NearDuplicates,
               0 AS ExcludedWebRule, 0 AS Unmapped, 0 AS InactiveEvents, CAST(NULL AS DATETIME2(3)) AS BatchMark;
        SELECT CAST(NULL AS INT) AS EmployeeId, CAST(NULL AS DATE) AS FromDate, CAST(NULL AS DATE) AS ToDate WHERE 1 = 0;
        RETURN;
    END

    BEGIN TRY
        BEGIN TRAN;

        DECLARE @lock INT;
        EXEC @lock = sp_getapplock @Resource = N'HR_SYNC_LEGACY_PUNCHES', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 0;
        IF @lock < 0
        BEGIN
            ROLLBACK TRAN;
            SELECT CAST('LOCKED' AS VARCHAR(20)) AS Status, @srcRows AS SourceEvents, 0 AS ToInsert, 0 AS Inserted, 0 AS AlreadyExist, 0 AS NearDuplicates,
                   0 AS ExcludedWebRule, 0 AS Unmapped, 0 AS InactiveEvents, CAST(NULL AS DATETIME2(3)) AS BatchMark;
            SELECT CAST(NULL AS INT) AS EmployeeId, CAST(NULL AS DATE) AS FromDate, CAST(NULL AS DATE) AS ToDate WHERE 1 = 0;
            RETURN;
        END

        CREATE TABLE #emp (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, EmployeeID INT NOT NULL, IsActive BIT NOT NULL);
        INSERT #emp (Cedula, EmployeeID, IsActive)
        SELECT s.Cedula, MIN(e.EmployeeID), MIN(CAST(e.IsActive AS INT))
        FROM (SELECT DISTINCT Cedula FROM #src) s
        JOIN HR.tbl_People p ON p.IDCard COLLATE DATABASE_DEFAULT = s.Cedula
        JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID AND e.IsDeleted = 0
        GROUP BY s.Cedula HAVING COUNT(DISTINCT e.EmployeeID) = 1;

        SELECT EmployeeID, CAST(MIN(PunchTime) AS DATE) AS FirstWebDay INTO #fw
        FROM HR.tbl_AttendancePunches WHERE DeviceID LIKE 'WEB-%' GROUP BY EmployeeID;

        SELECT s.Cedula, s.PunchTime, s.PunchType, m.EmployeeID, m.IsActive,
               CASE WHEN m.EmployeeID IS NULL THEN 'sin_empleado_o_ambiguo'
                    WHEN w.FirstWebDay IS NOT NULL AND s.PunchTime >= CAST(w.FirstWebDay AS DATETIME2(3)) THEN 'excluida_regla_web'
                    WHEN EXISTS (SELECT 1 FROM HR.tbl_AttendancePunches p WHERE p.EmployeeID = m.EmployeeID AND p.PunchType = s.PunchType
                                   AND p.PunchTime >= DATEADD(SECOND, -1, s.PunchTime) AND p.PunchTime <= DATEADD(SECOND, 1, s.PunchTime)
                                   AND CAST(p.PunchTime AS DATETIME2(3)) = s.PunchTime) THEN 'ya_existe'
                    WHEN EXISTS (SELECT 1 FROM HR.tbl_AttendancePunches p WHERE p.EmployeeID = m.EmployeeID AND p.PunchType = s.PunchType
                                   AND p.PunchTime >= DATEADD(SECOND, -120, s.PunchTime) AND p.PunchTime <= DATEADD(SECOND, 120, s.PunchTime)) THEN 'casi_duplicada'
                    ELSE 'insertar' END AS Cls
        INTO #cls
        FROM #src s
        LEFT JOIN #emp m ON m.Cedula = s.Cedula
        LEFT JOIN #fw w ON w.EmployeeID = m.EmployeeID;

        DECLARE @toInsert INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'insertar');
        DECLARE @existing INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'ya_existe'), @near INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'casi_duplicada');
        DECLARE @excl INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'excluida_regla_web'), @unm INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'sin_empleado_o_ambiguo');
        DECLARE @inactive INT = (SELECT COUNT(*) FROM #cls WHERE Cls = 'insertar' AND IsActive = 0);
        DECLARE @minSrc DATETIME2(3) = (SELECT MIN(PunchTime) FROM #src);

        -- huellas de lo que no se debe tocar
        DECLARE @dupBefore INT = (SELECT COUNT(*) FROM (SELECT EmployeeID, CAST(PunchTime AS DATETIME2(3)) t, PunchType FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) GROUP BY EmployeeID, CAST(PunchTime AS DATETIME2(3)), PunchType HAVING COUNT(*) > 1) d);
        DECLARE @oldBefore BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType, DeviceID)) FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc));

        DECLARE @batch DATETIME2(3) = CAST(SYSDATETIME() AS DATETIME2(3));
        INSERT HR.tbl_AttendancePunches (EmployeeID, PunchTime, PunchType, CreatedAt)
        SELECT EmployeeID, PunchTime, PunchType, @batch FROM #cls WHERE Cls = 'insertar';
        DECLARE @inserted INT = @@ROWCOUNT;

        DECLARE @dupAfter INT = (SELECT COUNT(*) FROM (SELECT EmployeeID, CAST(PunchTime AS DATETIME2(3)) t, PunchType FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) GROUP BY EmployeeID, CAST(PunchTime AS DATETIME2(3)), PunchType HAVING COUNT(*) > 1) d);
        DECLARE @oldAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PunchID, EmployeeID, PunchTime, PunchType, DeviceID)) FROM HR.tbl_AttendancePunches WHERE PunchTime >= DATEADD(DAY, -2, @minSrc) AND CreatedAt <> @batch);
        IF @inserted <> @toInsert OR @dupAfter <> @dupBefore OR ISNULL(@oldBefore, 0) <> ISNULL(@oldAfter, 0)
            THROW 50841, 'Sincronización de picadas: una verificación anti-duplicado falló; todo revertido.', 1;

        DECLARE @status VARCHAR(20) = IIF(@Apply = 1, 'APPLIED', 'SHADOW');
        SELECT @status AS Status, @srcRows AS SourceEvents, @toInsert AS ToInsert, @inserted AS Inserted, @existing AS AlreadyExist, @near AS NearDuplicates,
               @excl AS ExcludedWebRule, @unm AS Unmapped, @inactive AS InactiveEvents, @batch AS BatchMark;
        SELECT EmployeeID AS EmployeeId, CAST(MIN(PunchTime) AS DATE) AS FromDate, CAST(MAX(PunchTime) AS DATE) AS ToDate
        FROM #cls WHERE Cls = 'insertar' GROUP BY EmployeeID;

        IF @Apply = 1 COMMIT TRAN; ELSE ROLLBACK TRAN;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        THROW;
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE HR.sp_SyncLegacyLeaves
    @FromDate DATE,
    @Apply    BIT = 0,
    @ToDate   DATE = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @FromDate IS NULL THROW 50842, 'FromDate es obligatorio.', 1;

    CREATE TABLE #src (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL, FechaD DATE NOT NULL, FechaH DATE NULL, HoraIng TIME(0) NULL, HoraSal TIME(0) NULL, Dias INT NULL, Horas INT NULL, Minutos INT NULL);
    INSERT #src (Cedula, FechaD, FechaH, HoraIng, HoraSal, Dias, Horas, Minutos)
    SELECT DISTINCT LTRIM(RTRIM(fun_identificacion)) COLLATE DATABASE_DEFAULT, fechad, fechah, CAST(hora_ing AS TIME(0)), CAST(horas_sal AS TIME(0)), dias, horas, minutos
    FROM HR.syn_LegacyLeaves
    WHERE fechad >= @FromDate AND (@ToDate IS NULL OR fechad <= @ToDate) AND fun_identificacion IS NOT NULL AND fechad IS NOT NULL;

    DECLARE @srcRows INT = (SELECT COUNT(*) FROM #src);
    IF @srcRows = 0
    BEGIN
        SELECT CAST('NO_SOURCE' AS VARCHAR(20)) AS Status, 0 AS SourceRows, 0 AS NewFullDays, 0 AS PermissionBlocks, 0 AS VacationBlocks, 0 AS HourlyNew,
               0 AS InsertedPermissions, 0 AS InsertedVacations, 0 AS Unmapped, CAST(NULL AS DATETIME2(7)) AS BatchMark;
        RETURN;
    END

    DECLARE @marker NVARCHAR(200) = N'[MIG-EST] Migrado de bdestadistico.vw_permisos_aprobados_vacaciones';
    DECLARE @workMin INT = ISNULL((SELECT TOP 1 TRY_CAST(Pvalues AS INT) FROM HR.tbl_Parameters WHERE name = 'WORK_MINUTES_PER_DAY' AND IsActive = 1), 480);
    DECLARE @today DATE = CAST(SYSDATETIME() AS DATE);

    BEGIN TRY
        BEGIN TRAN;

        DECLARE @lock INT;
        EXEC @lock = sp_getapplock @Resource = N'HR_SYNC_LEGACY_LEAVES', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 0;
        IF @lock < 0
        BEGIN
            ROLLBACK TRAN;
            SELECT CAST('LOCKED' AS VARCHAR(20)) AS Status, @srcRows AS SourceRows, 0 AS NewFullDays, 0 AS PermissionBlocks, 0 AS VacationBlocks, 0 AS HourlyNew,
                   0 AS InsertedPermissions, 0 AS InsertedVacations, 0 AS Unmapped, CAST(NULL AS DATETIME2(7)) AS BatchMark;
            RETURN;
        END

        CREATE TABLE #emp (Cedula VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, EmployeeID INT NOT NULL);
        INSERT #emp SELECT s.Cedula, MIN(e.EmployeeID)
        FROM (SELECT DISTINCT Cedula FROM #src) s
        JOIN HR.tbl_People p ON p.IDCard COLLATE DATABASE_DEFAULT = s.Cedula
        JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID AND e.IsDeleted = 0
        GROUP BY s.Cedula HAVING COUNT(DISTINCT e.EmployeeID) = 1;
        DECLARE @unmapped INT = (SELECT COUNT(DISTINCT Cedula) FROM #src) - (SELECT COUNT(*) FROM #emp);

        DECLARE @minD DATE = (SELECT MIN(FechaD) FROM #src), @maxD DATE = (SELECT MAX(ISNULL(FechaH, FechaD)) FROM #src);
        CREATE TABLE #cal (D DATE NOT NULL PRIMARY KEY, IsWork BIT NOT NULL);
        ;WITH n AS (SELECT TOP (DATEDIFF(DAY, @minD, @maxD) + 1) ROW_NUMBER() OVER (ORDER BY (SELECT 1)) - 1 AS i FROM sys.all_objects a CROSS JOIN sys.all_objects b)
        INSERT #cal (D, IsWork)
        SELECT DATEADD(DAY, i, @minD),
               CASE WHEN DATEDIFF(DAY, '19000106', DATEADD(DAY, i, @minD)) % 7 IN (0, 1)
                      OR EXISTS (SELECT 1 FROM HR.tbl_Holidays h WHERE h.IsActive = 1 AND CAST(h.HolidayDate AS DATE) = DATEADD(DAY, i, @minD)) THEN 0 ELSE 1 END
        FROM n;

        -- DÍA COMPLETO: solo los días aún NO cubiertos
        SELECT DISTINCT m.EmployeeID, s.FechaD AS D
        INTO #fd
        FROM #src s JOIN #emp m ON m.Cedula = s.Cedula
        WHERE s.Dias = 1 AND (s.FechaH IS NULL OR s.FechaH = s.FechaD)
          AND NOT EXISTS (SELECT 1 FROM HR.tbl_Permissions p WHERE p.EmployeeID = m.EmployeeID AND p.Status = 'Approved' AND ISNULL(p.HourTaken, 0) >= @workMin
                            AND CAST(p.StartDate AS DATE) <= s.FechaD AND CAST(p.EndDate AS DATE) >= s.FechaD)
          AND NOT EXISTS (SELECT 1 FROM HR.tbl_Vacations v WHERE v.EmployeeID = m.EmployeeID AND v.IsDeleted = 0 AND v.Status IN ('Planned','Approved','InProgress','Completed')
                            AND v.StartDate <= s.FechaD AND v.EndDate >= s.FechaD);
        DECLARE @fdNew INT = (SELECT COUNT(*) FROM #fd);

        SELECT f.EmployeeID, f.D, c.IsWork, LAG(f.D) OVER (PARTITION BY f.EmployeeID ORDER BY f.D) AS PrevD
        INTO #fd1 FROM #fd f JOIN #cal c ON c.D = f.D;
        SELECT x.EmployeeID, x.D, x.IsWork,
               SUM(CASE WHEN x.PrevD IS NULL OR EXISTS (SELECT 1 FROM #cal k WHERE k.D > x.PrevD AND k.D < x.D AND k.IsWork = 1) THEN 1 ELSE 0 END)
                   OVER (PARTITION BY x.EmployeeID ORDER BY x.D ROWS UNBOUNDED PRECEDING) AS BlockNo
        INTO #fdb FROM #fd1 x;
        SELECT EmployeeID, BlockNo, MIN(D) AS StartD, MAX(D) AS EndD, COUNT(*) AS Rows_, SUM(CAST(IsWork AS INT)) AS WorkDays
        INTO #blocks FROM #fdb GROUP BY EmployeeID, BlockNo;
        DECLARE @blkPerm INT = (SELECT COUNT(*) FROM #blocks WHERE WorkDays BETWEEN 1 AND 5), @blkVac INT = (SELECT COUNT(*) FROM #blocks WHERE WorkDays > 5);

        -- POR HORAS
        SELECT m.EmployeeID,
               DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), s.HoraIng), CAST(s.FechaD AS DATETIME2(0))) AS StartDT,
               DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00:00' AS TIME), s.HoraSal), CAST(s.FechaD AS DATETIME2(0))) AS EndDT,
               ISNULL(NULLIF(ISNULL(s.Horas, 0) * 60 + ISNULL(s.Minutos, 0), 0), DATEDIFF(MINUTE, s.HoraIng, s.HoraSal)) AS Mins
        INTO #hr0 FROM #src s JOIN #emp m ON m.Cedula = s.Cedula
        WHERE s.Dias IS NULL AND s.HoraIng IS NOT NULL AND s.HoraSal IS NOT NULL;
        SELECT DISTINCT EmployeeID, StartDT, EndDT, Mins INTO #hr FROM #hr0 WHERE EndDT > StartDT AND Mins BETWEEN 1 AND @workMin - 1;
        DELETE h FROM #hr h WHERE EXISTS (SELECT 1 FROM HR.tbl_Permissions p WHERE p.EmployeeID = h.EmployeeID AND p.Status IN ('Approved','Pending') AND p.StartDate < h.EndDT AND p.EndDate > h.StartDT);
        DECLARE @hrNew INT = (SELECT COUNT(*) FROM #hr);

        DECLARE @oldPermSum BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PermissionID, EmployeeID, PermissionTypeID, StartDate, EndDate, Status, HourTaken)) FROM HR.tbl_Permissions);
        DECLARE @oldVacSum BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(VacationID, EmployeeID, StartDate, EndDate, Status, IsDeleted)) FROM HR.tbl_Vacations);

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

        DECLARE @oldPermAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(PermissionID, EmployeeID, PermissionTypeID, StartDate, EndDate, Status, HourTaken)) FROM HR.tbl_Permissions WHERE CreatedAt <> @batch);
        DECLARE @oldVacAfter BIGINT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(VacationID, EmployeeID, StartDate, EndDate, Status, IsDeleted)) FROM HR.tbl_Vacations WHERE CreatedAt <> @batch);
        DECLARE @overlap INT = (SELECT COUNT(*) FROM HR.tbl_Permissions n WHERE n.CreatedAt = @batch AND n.HourTaken >= @workMin AND (
                EXISTS (SELECT 1 FROM HR.tbl_Permissions o WHERE o.EmployeeID = n.EmployeeID AND o.CreatedAt <> @batch AND o.Status = 'Approved' AND ISNULL(o.HourTaken, 0) >= @workMin AND o.StartDate <= n.EndDate AND o.EndDate >= n.StartDate)
             OR EXISTS (SELECT 1 FROM HR.tbl_Vacations v WHERE v.EmployeeID = n.EmployeeID AND v.IsDeleted = 0 AND v.CreatedAt <> @batch AND v.Status IN ('Planned','Approved','InProgress','Completed') AND CAST(v.StartDate AS DATETIME2) <= n.EndDate AND DATEADD(DAY, 1, CAST(v.EndDate AS DATETIME2)) > n.StartDate)));
        IF @insPermBlocks <> @blkPerm OR @insPermHours <> @hrNew OR @insVac <> @blkVac OR @overlap <> 0
           OR ISNULL(@oldPermSum, 0) <> ISNULL(@oldPermAfter, 0) OR ISNULL(@oldVacSum, 0) <> ISNULL(@oldVacAfter, 0)
            THROW 50843, 'Sincronización de permisos: una verificación anti-duplicado falló; todo revertido.', 1;

        DECLARE @status VARCHAR(20) = IIF(@Apply = 1, 'APPLIED', 'SHADOW');
        SELECT @status AS Status, @srcRows AS SourceRows, @fdNew AS NewFullDays, @blkPerm AS PermissionBlocks, @blkVac AS VacationBlocks, @hrNew AS HourlyNew,
               @insPermBlocks + @insPermHours AS InsertedPermissions, @insVac AS InsertedVacations, @unmapped AS Unmapped, @batch AS BatchMark;

        IF @Apply = 1 COMMIT TRAN; ELSE ROLLBACK TRAN;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        THROW;
    END CATCH
END;
GO
