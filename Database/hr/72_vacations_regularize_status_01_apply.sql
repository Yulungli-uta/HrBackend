/* =====================================================================
   72_vacations_regularize_status_01_apply.sql
   Regulariza vacaciones individuales cuyo estado quedó atrasado (no existe tarea que los avance):
     - Approved con hoy dentro del rango                -> InProgress
     - InProgress o Approved con fin anterior a hoy     -> Completed
     - Planned (sin aprobar) con inicio ya pasado       -> Canceled
   Solo cambia Status/UpdatedAt. NO toca saldos: se verifica que ninguna tenga reservas de saldo (las migradas no las tienen).
   No envía correos (es SQL). Uso (sqlcmd):  -v Commit=0 simula;  -v Commit=1 aplica (exige 72_..._00_backup.sql).
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50380, 'Commit debe ser 0 o 1.', 1;
IF '$(Commit)' = '1' AND OBJECT_ID(N'HR.tbl_Vacations_bak_20261127', N'U') IS NULL THROW 50381, 'Falta el respaldo: ejecutar 72_vacations_regularize_status_00_backup.sql antes.', 1;

DECLARE @hoy DATE = CAST(SYSDATETIME() AS DATE);
SELECT v.VacationID, v.Status AS Antes,
  CASE WHEN v.Status = 'Approved'   AND v.StartDate <= @hoy AND v.EndDate >= @hoy THEN 'InProgress'
       WHEN v.Status IN ('InProgress','Approved') AND v.EndDate < @hoy THEN 'Completed'
       WHEN v.Status = 'Planned' AND v.StartDate <= @hoy THEN 'Canceled' END AS Despues
INTO #cambios FROM HR.tbl_Vacations v WHERE v.IsDeleted = 0;
DELETE FROM #cambios WHERE Despues IS NULL;

DECLARE @conReserva INT = (SELECT COUNT(*) FROM #cambios c WHERE EXISTS (SELECT 1 FROM HR.tbl_TimeBalanceMovements m WHERE m.SourceModule IN ('VACATION_RESERVE') AND m.SourceID LIKE 'VAC_RESERVE|' + CAST(c.VacationID AS VARCHAR(12)) + '|%'));
DECLARE @total INT = (SELECT COUNT(*) FROM #cambios);
DECLARE @balAntes BIGINT = (SELECT SUM(CAST(VacationAvailableMin AS BIGINT)) FROM HR.tbl_TimeBalances);

BEGIN TRAN;
UPDATE v SET v.Status = c.Despues, v.UpdatedAt = SYSDATETIME()
FROM HR.tbl_Vacations v JOIN #cambios c ON c.VacationID = v.VacationID;
DECLARE @act INT = @@ROWCOUNT;

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(140), ok BIT, detalle NVARCHAR(200));
INSERT @checks (prueba, ok, detalle) VALUES
 (N'Ninguna tiene reservas de saldo (no hay efecto en saldos)', IIF(@conReserva = 0, 1, 0), CAST(@conReserva AS NVARCHAR(20))),
 (N'Filas actualizadas = filas a cambiar', IIF(@act = @total, 1, 0), CONCAT(@act, N' de ', @total)),
 (N'Los saldos no cambiaron', IIF((SELECT SUM(CAST(VacationAvailableMin AS BIGINT)) FROM HR.tbl_TimeBalances) = @balAntes, 1, 0), N''),
 (N'Ya no quedan InProgress vencidas', IIF(NOT EXISTS (SELECT 1 FROM HR.tbl_Vacations WHERE IsDeleted = 0 AND Status = 'InProgress' AND EndDate < @hoy), 1, 0), N''),
 (N'Ya no quedan Approved/Planned con inicio pasado fuera de rango', IIF(NOT EXISTS (SELECT 1 FROM HR.tbl_Vacations WHERE IsDeleted = 0 AND ((Status = 'Planned' AND StartDate <= @hoy) OR (Status = 'Approved' AND EndDate < @hoy))), 1, 0), N'');
SELECT n, prueba, ok, detalle FROM @checks;
SELECT Antes, Despues, COUNT(*) AS filas FROM #cambios GROUP BY Antes, Despues ORDER BY 1, 2;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50382, 'Una verificación falló: todo revertido.', 1; END
IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
