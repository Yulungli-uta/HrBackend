/* 78 rollback: elimina las tablas de tareas programadas y las 2 columnas nuevas del log. Uso (sqlcmd -I). */
SET NOCOUNT ON; SET XACT_ABORT ON;
BEGIN TRAN;
IF OBJECT_ID(N'HR.tbl_ScheduledJobHistory', N'U') IS NOT NULL DROP TABLE HR.tbl_ScheduledJobHistory;
IF OBJECT_ID(N'HR.tbl_ScheduledJobs', N'U') IS NOT NULL DROP TABLE HR.tbl_ScheduledJobs;
IF COL_LENGTH('HR.tbl_JobExecutionLog', 'ResultSummary') IS NOT NULL ALTER TABLE HR.tbl_JobExecutionLog DROP COLUMN ResultSummary;
IF COL_LENGTH('HR.tbl_JobExecutionLog', 'TriggeredBy') IS NOT NULL ALTER TABLE HR.tbl_JobExecutionLog DROP COLUMN TriggeredBy;
COMMIT TRAN; PRINT 'REVERSIÓN APLICADA.';
