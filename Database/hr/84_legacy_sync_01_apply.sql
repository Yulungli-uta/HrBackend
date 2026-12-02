/* =====================================================================
   84_legacy_sync_01_apply.sql — Sincronización continua con el legado (picadas y permisos/vacaciones)
   Crea (NO toca datos de asistencia, permisos ni vacaciones):
     - Sinónimos HR.syn_LegacyAttendance -> [10.102.1.8].bdControlAcceso.dbo.registros_asistencias y
                  HR.syn_LegacyLeaves    -> [10.102.1.8].bdestadistico.dbo.vw_permisos_aprobados_vacaciones (servidor vinculado ya existente; solo lectura);
     - Parámetros (todos en OFF/valores prudentes): LEGACY_PUNCH_SYNC_MODE, LEGACY_LEAVE_SYNC_MODE, LEGACY_PUNCH_WINDOW_DAYS, LEGACY_LEAVE_WINDOW_DAYS;
     - Dos filas en HR.tbl_ScheduledJobs (inactivas) para las tareas LegacyPunchSyncJob y LegacyLeaveSyncJob.
   Los procedimientos HR.sp_SyncLegacyPunches / HR.sp_SyncLegacyLeaves se crean con 84_legacy_sync_02_procedures.sql (ejecutar ANTES o después, sin orden).
   Con modo OFF las tareas solo SIMULAN (informan qué insertarían, sin escribir). Para escribir: cambiar el parámetro a ON.
   Uso (sqlcmd -I):  -v Commit=0   simula y revierte;  -v Commit=1  aplica.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50850, 'Commit debe ser 0 o 1.', 1;
IF OBJECT_ID(N'HR.syn_LegacyAttendance') IS NOT NULL OR OBJECT_ID(N'HR.syn_LegacyLeaves') IS NOT NULL OR EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name LIKE N'LEGACY[_]%[_]SYNC[_]MODE')
    THROW 50851, 'Ya existe parte de la sincronización con el legado: revise antes de continuar.', 1;
IF NOT EXISTS (SELECT 1 FROM sys.servers WHERE name = N'10.102.1.8') THROW 50852, 'No existe el servidor vinculado 10.102.1.8.', 1;

BEGIN TRAN;

CREATE SYNONYM HR.syn_LegacyAttendance FOR [10.102.1.8].[bdControlAcceso].[dbo].[registros_asistencias];
CREATE SYNONYM HR.syn_LegacyLeaves     FOR [10.102.1.8].[bdestadistico].[dbo].[vw_permisos_aprobados_vacaciones];

INSERT HR.tbl_Parameters (name, Pvalues, Description, DataType, IsActive) VALUES
 (N'LEGACY_PUNCH_SYNC_MODE',  N'OFF', N'Sincronización de picadas con el biométrico legado: OFF (solo simula e informa) u ON (inserta las picadas nuevas)', N'TEXTO', 1),
 (N'LEGACY_LEAVE_SYNC_MODE',  N'OFF', N'Sincronización de permisos y vacaciones con el sistema legado: OFF (solo simula e informa) u ON (inserta los nuevos)', N'TEXTO', 1),
 (N'LEGACY_PUNCH_WINDOW_DAYS', N'1',  N'Días hacia atrás que se sincronizan del biométrico legado en cada pasada programada: 1 = solo el día anterior', N'NUMERO', 1),
 (N'LEGACY_LEAVE_WINDOW_DAYS', N'1', N'Días hacia atrás desde los que se sincronizan permisos y vacaciones del legado en cada pasada programada: 1 = solo el día anterior', N'NUMERO', 1);

INSERT HR.tbl_ScheduledJobs (JobKey, Name, Category, Description, CronExpression, IsEnabled, IsCritical, ModeParameter, ManualBlockedReason) VALUES
 (N'LegacyPunchSyncJob', N'Sincronización de picadas del biométrico legado', N'Asistencia', N'Trae a HR las picadas nuevas del biométrico legado (solo inserta, sin duplicar) y reprocesa los días afectados.', N'0 0 6 * * ?', 0, 0, N'LEGACY_PUNCH_SYNC_MODE', NULL),
 (N'LegacyLeaveSyncJob', N'Sincronización de permisos y vacaciones del legado', N'Permisos',   N'Trae a HR los permisos y vacaciones aprobados nuevos del sistema legado (solo inserta, sin duplicar).', N'0 30 6 * * ?', 0, 0, N'LEGACY_LEAVE_SYNC_MODE', NULL);

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(160), ok BIT, detalle NVARCHAR(100));
INSERT @checks (prueba, ok, detalle) VALUES
 (N'Sinónimos creados y legibles',                 IIF(OBJECT_ID(N'HR.syn_LegacyAttendance') IS NOT NULL AND OBJECT_ID(N'HR.syn_LegacyLeaves') IS NOT NULL, 1, 0), N''),
 (N'4 parámetros creados, modos en OFF',           IIF((SELECT COUNT(*) FROM HR.tbl_Parameters WHERE name LIKE N'LEGACY[_]%') = 4 AND (SELECT COUNT(*) FROM HR.tbl_Parameters WHERE name LIKE N'LEGACY[_]%[_]SYNC[_]MODE' AND Pvalues = N'OFF') = 2, 1, 0), N''),
 (N'2 tareas creadas, inactivas',                  IIF((SELECT COUNT(*) FROM HR.tbl_ScheduledJobs WHERE JobKey IN (N'LegacyPunchSyncJob', N'LegacyLeaveSyncJob') AND IsEnabled = 0) = 2, 1, 0), N'');
SELECT n, prueba, ok, detalle FROM @checks;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50853, 'Una verificación falló: todo revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
