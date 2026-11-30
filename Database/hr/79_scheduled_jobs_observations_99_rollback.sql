/* 79 rollback: vuelve a dejar vacías las observaciones migradas por el script 79 y borra su renglón de historial. Uso (sqlcmd -I). */
SET NOCOUNT ON; SET XACT_ABORT ON;
BEGIN TRAN;
DELETE h FROM HR.tbl_ScheduledJobHistory h WHERE h.FieldName = N'Observations' AND h.Reason = N'Texto migrado desde la pantalla de tareas';
UPDATE HR.tbl_ScheduledJobs SET Observations = NULL WHERE JobKey IN (N'DailyAttendanceCalculationJob', N'DailyContractExpirationJob', N'DailyStudentEnrollmentSyncJob', N'DinardapSenescytSyncJob');
COMMIT TRAN; PRINT 'REVERSIÓN APLICADA.';
