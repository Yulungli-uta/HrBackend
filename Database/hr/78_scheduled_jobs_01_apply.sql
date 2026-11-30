/* =====================================================================
   78_scheduled_jobs_01_apply.sql
   Parametrización de tareas programadas (Quartz): horario cron, activa/inactiva, vigencia de registro, auditoría y resumen de la última ejecución,
   más historial de cambios y dos columnas nuevas en el log de ejecuciones. Los valores iniciales reproducen EXACTAMENTE el horario que hoy tiene el código:
   al publicar no cambia nada hasta que alguien edite una fila. Las fechas de activación/inactivación son solo registro (cuándo se hizo el cambio).
   Incluye la notificación por correo: NotifyOnFailure, NotifyAfterFailures (fallos seguidos que la disparan) y NotificationEmails (los correos los escribe el administrador).
   Uso (sqlcmd -I):  -v Commit=0 simula y revierte;  -v Commit=1 aplica. Reversión: 78_scheduled_jobs_99_rollback.sql
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50780, 'Commit debe ser 0 o 1.', 1;
IF OBJECT_ID(N'HR.tbl_ScheduledJobs', N'U') IS NOT NULL THROW 50781, 'HR.tbl_ScheduledJobs ya existe.', 1;
IF COL_LENGTH('HR.tbl_JobExecutionLog', 'ResultSummary') IS NOT NULL THROW 50782, 'El log ya tiene ResultSummary.', 1;

BEGIN TRY
BEGIN TRAN;

CREATE TABLE HR.tbl_ScheduledJobs (
    JobID               INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ScheduledJobs PRIMARY KEY,
    JobKey              NVARCHAR(100)  NOT NULL CONSTRAINT UQ_ScheduledJobs_JobKey UNIQUE,
    Name                NVARCHAR(150)  NOT NULL,
    Category            NVARCHAR(50)   NOT NULL,
    Description         NVARCHAR(500)  NULL,
    CronExpression      NVARCHAR(100)  NULL,                      -- formato Quartz (6-7 campos); NULL = solo manual
    TimeZoneId          NVARCHAR(60)   NOT NULL CONSTRAINT DF_ScheduledJobs_Tz DEFAULT ('America/Guayaquil'),
    MinIntervalSeconds  INT            NOT NULL CONSTRAINT DF_ScheduledJobs_MinInt DEFAULT (60) CONSTRAINT CK_ScheduledJobs_MinInt CHECK (MinIntervalSeconds >= 1),
    IsEnabled           BIT            NOT NULL CONSTRAINT DF_ScheduledJobs_Enabled DEFAULT (1),
    IsCritical          BIT            NOT NULL CONSTRAINT DF_ScheduledJobs_Critical DEFAULT (0),
    ModeParameter       NVARCHAR(100)  NULL,                      -- parámetro ON/OFF (HR.tbl_Parameters) que decide si la tarea escribe datos
    ManualBlockedReason NVARCHAR(300)  NULL,                      -- motivo por el que no se puede ejecutar desde el catálogo (p. ej. requiere parámetros)
    ActivatedAt         DATETIME2      NULL,
    ActivatedBy         INT            NULL CONSTRAINT FK_ScheduledJobs_ActivatedBy REFERENCES HR.tbl_Employees (EmployeeID),
    DeactivatedAt       DATETIME2      NULL,
    DeactivatedBy       INT            NULL CONSTRAINT FK_ScheduledJobs_DeactivatedBy REFERENCES HR.tbl_Employees (EmployeeID),
    DeactivationReason  NVARCHAR(300)  NULL,
    Observations        NVARCHAR(1000) NULL,
    NotifyOnFailure     BIT            NOT NULL CONSTRAINT DF_ScheduledJobs_NotifyFail DEFAULT (0),   -- avisar por correo cuando la tarea falle
    NotifyAfterFailures INT            NOT NULL CONSTRAINT DF_ScheduledJobs_NotifyAfter DEFAULT (1) CONSTRAINT CK_ScheduledJobs_NotifyAfter CHECK (NotifyAfterFailures >= 1),
    NotificationEmails  NVARCHAR(500)  NULL,                      -- uno o varios correos separados por ';'
    LastNotifiedAt      DATETIME2      NULL,
    LastRunAt           DATETIME2      NULL,
    LastRunStatus       NVARCHAR(40)   NULL,
    LastRunDurationMs   INT            NULL,
    LastRunError        NVARCHAR(500)  NULL,
    LastRunSource       NVARCHAR(40)   NULL,
    LastRunBy           INT            NULL,
    LastSuccessAt       DATETIME2      NULL,
    ConsecutiveFailures INT            NOT NULL CONSTRAINT DF_ScheduledJobs_Fails DEFAULT (0),
    LastEvaluatedAt     DATETIME2      NULL,
    CreatedAt           DATETIME2      NOT NULL CONSTRAINT DF_ScheduledJobs_CreatedAt DEFAULT (SYSDATETIME()),
    CreatedBy           INT            NULL,
    UpdatedAt           DATETIME2      NULL,
    UpdatedBy           INT            NULL,
    RowVersion          ROWVERSION     NOT NULL
);

CREATE TABLE HR.tbl_ScheduledJobHistory (
    HistoryID  BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ScheduledJobHistory PRIMARY KEY,
    JobID      INT           NOT NULL CONSTRAINT FK_ScheduledJobHistory_Job REFERENCES HR.tbl_ScheduledJobs (JobID),
    ChangedAt  DATETIME2     NOT NULL CONSTRAINT DF_ScheduledJobHistory_At DEFAULT (SYSDATETIME()),
    ChangedBy  INT           NULL,
    FieldName  NVARCHAR(50)  NOT NULL,
    OldValue   NVARCHAR(500) NULL,
    NewValue   NVARCHAR(500) NULL,
    Reason     NVARCHAR(300) NULL
);
CREATE INDEX IX_ScheduledJobHistory_Job ON HR.tbl_ScheduledJobHistory (JobID, ChangedAt DESC);

EXEC (N'ALTER TABLE HR.tbl_JobExecutionLog ADD ResultSummary NVARCHAR(500) NULL, TriggeredBy INT NULL;');

-- Valores iniciales = horario actual del código (QuartzConfiguration.cs)
INSERT HR.tbl_ScheduledJobs (JobKey, Name, Category, Description, CronExpression, IsCritical, ModeParameter, ManualBlockedReason) VALUES
 (N'DailyAttendanceCalculationJob',     N'Cruce de picadas',                                   N'Asistencia',   N'Calcula la asistencia del día anterior (ausencias, atrasos, permisos, vacaciones, horas extra).', N'0 0 7 * * ?', 1, NULL, NULL),
 (N'AttendanceReprocessJob',            N'Reproceso de asistencia',                            N'Asistencia',   N'Recalcula solo los empleados y fechas de permisos, vacaciones y planes aprobados, editados o cancelados tarde.', N'0 0/5 * * * ?', 0, N'ATT_REPROCESS_MODE', NULL),
 (N'AttendanceReconciliationJob',       N'Conciliación de asistencia',                         N'Asistencia',   N'Informe de diferencias entre asistencia calculada y permisos/vacaciones vigentes (no corrige).', N'0 0 3 1 * ?', 0, NULL, NULL),
 (N'MonthlyAccrueVacationBalanceJob',   N'Acreditación de saldos de vacaciones',               N'Vacaciones',   N'Acredita el saldo mensual de vacaciones del mes anterior (con control anti-duplicación).', N'0 30 0 1 * ?', 1, NULL, NULL),
 (N'DailyMassVacationPlanTransitionJob',N'Transición de planes masivos de vacaciones',         N'Vacaciones',   N'Pasa los planes masivos a En ejecución / Finalizado según sus fechas.', N'0 0 1 * * ?', 0, NULL, NULL),
 (N'OccupationalMedicalSyncJob',        N'Sincronización de permisos del médico ocupacional',  N'Permisos',     N'Crea, actualiza o retira permisos desde las solicitudes aprobadas en el sistema del médico ocupacional.', N'0 15,45 6-19 * * ?', 0, N'OCC_MED_SYNC_MODE', NULL),
 (N'DailyContractExpirationJob',        N'Vencimiento de contratos',                           N'Contratos',    N'Marca como VENCIDO los contratos vigentes vencidos y deshabilita sus cuentas AD.', N'0 0 2 * * ?', 0, NULL, NULL),
 (N'DailyStudentEnrollmentSyncJob',     N'Sincronización de matrículas de estudiantes',        N'Integraciones',N'Sincroniza matrículas por período.', NULL, 0, NULL, N'Requiere indicar el período: use la opción de matrículas de esta pantalla.'),
 (N'DinardapSenescytSyncJob',           N'Sincronización DINARDAP / SENESCYT',                 N'Integraciones',N'Consulta títulos y datos de los empleados activos.', NULL, 0, NULL, NULL),
 (N'PublicationSyncJob',                N'Sincronización de publicaciones científicas',        N'Integraciones',N'Sincroniza masivamente publicaciones (Scopus/ORCID).', NULL, 0, NULL, NULL);

-- Resumen de última ejecución a partir del log existente (clave sin el prefijo DEFAULT.)
UPDATE j SET LastRunAt = x.StartedAt, LastRunStatus = x.Status, LastRunDurationMs = x.DurationMs, LastRunError = LEFT(x.ErrorMessage, 500), LastRunSource = x.Source
FROM HR.tbl_ScheduledJobs j
JOIN (SELECT REPLACE(JobName, 'DEFAULT.', '') AS JobKey, StartedAt, Status, DurationMs, ErrorMessage, Source,
             ROW_NUMBER() OVER (PARTITION BY REPLACE(JobName, 'DEFAULT.', '') ORDER BY StartedAt DESC) AS rn
      FROM HR.tbl_JobExecutionLog) x ON x.JobKey = j.JobKey AND x.rn = 1;
UPDATE j SET LastSuccessAt = (SELECT MAX(StartedAt) FROM HR.tbl_JobExecutionLog l WHERE REPLACE(l.JobName, 'DEFAULT.', '') = j.JobKey AND l.Status = 'Success')
FROM HR.tbl_ScheduledJobs j;

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(160), ok BIT, detalle NVARCHAR(100));
INSERT @checks (prueba, ok, detalle) VALUES
 (N'10 tareas sembradas',                              IIF((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs) = 10, 1, 0), CAST((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs) AS NVARCHAR(10))),
 (N'7 con horario y 3 solo manuales',                  IIF((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs WHERE CronExpression IS NOT NULL) = 7, 1, 0), N''),
 (N'Todas activas (igual que hoy)',                    IIF((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs WHERE IsEnabled = 1) = 10, 1, 0), N''),
 (N'Columnas de notificación por correo',              IIF(COL_LENGTH('HR.tbl_ScheduledJobs', 'NotificationEmails') IS NOT NULL AND COL_LENGTH('HR.tbl_ScheduledJobs', 'NotifyOnFailure') IS NOT NULL, 1, 0), N''),
 (N'Log con columnas nuevas',                          IIF(COL_LENGTH('HR.tbl_JobExecutionLog', 'ResultSummary') IS NOT NULL AND COL_LENGTH('HR.tbl_JobExecutionLog', 'TriggeredBy') IS NOT NULL, 1, 0), N''),
 (N'Resumen de última ejecución cargado del log',      IIF((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs WHERE LastRunAt IS NOT NULL) >= 4, 1, 0), CAST((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs WHERE LastRunAt IS NOT NULL) AS NVARCHAR(10)));
SELECT n, prueba, ok, detalle FROM @checks;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50783, 'Una verificación falló: todo revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    THROW;
END CATCH
