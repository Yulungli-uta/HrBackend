/* 84_legacy_sync_99_rollback.sql — retira la sincronización con el legado (sinónimos, parámetros, tareas y procedimientos).
   NO revierte datos ya sincronizados: eso se hace por marca de lote con 82_punches_delta_99_rollback.sql / 83_permissions_delta_99_rollback.sql.
   Uso (sqlcmd -I): -v Commit=0|1 */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50854, 'Commit debe ser 0 o 1.', 1;
BEGIN TRAN;
DELETE h FROM HR.tbl_ScheduledJobHistory h JOIN HR.tbl_ScheduledJobs j ON j.JobID = h.JobID WHERE j.JobKey IN (N'LegacyPunchSyncJob', N'LegacyLeaveSyncJob');
DELETE FROM HR.tbl_ScheduledJobs WHERE JobKey IN (N'LegacyPunchSyncJob', N'LegacyLeaveSyncJob');
DELETE FROM HR.tbl_Parameters WHERE name IN (N'LEGACY_PUNCH_SYNC_MODE', N'LEGACY_LEAVE_SYNC_MODE', N'LEGACY_PUNCH_WINDOW_DAYS', N'LEGACY_LEAVE_WINDOW_DAYS');
IF OBJECT_ID(N'HR.syn_LegacyAttendance') IS NOT NULL DROP SYNONYM HR.syn_LegacyAttendance;
IF OBJECT_ID(N'HR.syn_LegacyLeaves') IS NOT NULL DROP SYNONYM HR.syn_LegacyLeaves;
IF OBJECT_ID(N'HR.sp_SyncLegacyPunches') IS NOT NULL DROP PROCEDURE HR.sp_SyncLegacyPunches;
IF OBJECT_ID(N'HR.sp_SyncLegacyLeaves') IS NOT NULL DROP PROCEDURE HR.sp_SyncLegacyLeaves;
IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'RETIRADO.'; END ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN (Commit=0).'; END
