/* =====================================================================
   79_scheduled_jobs_observations_01_apply.sql
   Pasa a la columna Observations de HR.tbl_ScheduledJobs las notas informativas que antes estaban fijas en las tarjetas de la pantalla de tareas
   (cruce de picadas, vencimiento de contratos, matrículas y SENESCYT/DINARDAP). Solo escribe donde Observations está vacío y deja el renglón de historial.
   Uso (sqlcmd -I):  -v Commit=0 simula y revierte;  -v Commit=1 aplica. Reversión: 79_scheduled_jobs_observations_99_rollback.sql
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50790, 'Commit debe ser 0 o 1.', 1;
IF OBJECT_ID(N'HR.tbl_ScheduledJobs', N'U') IS NULL THROW 50791, 'Falta el script 78.', 1;

BEGIN TRY
BEGIN TRAN;
DECLARE @n TABLE (JobKey NVARCHAR(100), Obs NVARCHAR(1000));
INSERT @n VALUES
 (N'DailyAttendanceCalculationJob', N'Proceso oficial y completo de asistencia: ya no hace falta ejecutar por separado nocturnos, justificaciones ni horas extra/recuperación. Los resultados se guardan automáticamente en la base de datos. La ejecución programada procesa solo el día anterior; para un rango de fechas use la pestaña Ejecución manual (con rangos amplios puede tardar bastante).'),
 (N'DailyContractExpirationJob',  N'Aplica solo a contratos VIGENTE con fecha fin anterior a hoy y sin addenda activa. Deshabilitar las cuentas AD requiere que la cuenta de servicio esté configurada en producción. La deshabilitación no se puede deshacer desde esta pantalla: use Gestión AD Local.'),
 (N'DailyStudentEnrollmentSyncJob', N'El origen de datos de matrícula debe estar configurado (tabla SQL o API externa). La cuenta de servicio de RepositoryUta debe estar configurada en producción. Configure StudentEmployeeTypeIds = [0] en el appsettings de RepositoryUta. Requiere indicar el período en la pestaña Ejecución manual.'),
 (N'DinardapSenescytSyncJob',     N'Requiere el permiso DINARDAP_HR.READ. Deduplica por número de registro SENESCYT: nunca modifica un título ya existente. Los niveles/grados que DINARDAP no tiene catalogados quedan marcados para revisión manual, no se pierden.');

INSERT HR.tbl_ScheduledJobHistory (JobID, ChangedBy, FieldName, OldValue, NewValue, Reason)
SELECT j.JobID, NULL, N'Observations', NULL, LEFT(n.Obs, 500), N'Texto migrado desde la pantalla de tareas'
FROM HR.tbl_ScheduledJobs j JOIN @n n ON n.JobKey = j.JobKey WHERE j.Observations IS NULL;

UPDATE j SET Observations = n.Obs, UpdatedAt = SYSDATETIME()
FROM HR.tbl_ScheduledJobs j JOIN @n n ON n.JobKey = j.JobKey WHERE j.Observations IS NULL;

DECLARE @filled INT = (SELECT COUNT(*) FROM HR.tbl_ScheduledJobs WHERE Observations IS NOT NULL);
SELECT JobKey, LEN(Observations) AS caracteres FROM HR.tbl_ScheduledJobs WHERE Observations IS NOT NULL ORDER BY JobID;
IF @filled <> 4 BEGIN ROLLBACK TRAN; THROW 50792, 'Se esperaban 4 observaciones: revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    THROW;
END CATCH
