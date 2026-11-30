/* =====================================================================
   71_massvac3_revert_01_apply.sql
   Revierte los descuentos nocturnos erróneos del plan masivo #3 (plan de prueba de 1 día que no pasaba a "En ejecución" y
   se repetía cada noche; anulado el 2026-11-27). Para cada (empleado, régimen) acredita la suma exacta de lo descontado
   con un movimiento 'MASSVAC_3_REVERSAL' de SourceID único (idempotente: no se aplica dos veces).

   Uso (sqlcmd):  -v Commit=0 simula y revierte;  -v Commit=1 aplica (exige el respaldo de 71_massvac3_revert_00_backup.sql).
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50370, 'Commit debe ser 0 o 1.', 1;
IF '$(Commit)' = '1' AND (OBJECT_ID(N'HR.tbl_TimeBalances_bak_20261127', N'U') IS NULL OR OBJECT_ID(N'HR.tbl_TimeBalanceMovements_massvac3_bak_20261127', N'U') IS NULL)
    THROW 50371, 'Falta el respaldo: ejecutar 71_massvac3_revert_00_backup.sql antes.', 1;
IF EXISTS (SELECT 1 FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'MASSVAC_3_REVERSAL')
    THROW 50372, 'La reversión del plan #3 ya fue aplicada.', 1;
IF NOT EXISTS (SELECT 1 FROM HR.tbl_MassVacationPlan p JOIN HR.ref_Types t ON t.TypeID = p.StatusTypeId WHERE p.PlanId = 3 AND t.Name = N'CANCELLED')
    THROW 50373, 'El plan #3 debe estar anulado antes de revertir (si no, seguiría descontando).', 1;

SELECT EmployeeID, LaborRegimeId, SUM(DeltaVacationMin) AS Descontado, COUNT(*) AS Noches
INTO #rev FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'BULK_LOAD_MASSVAC_3' GROUP BY EmployeeID, LaborRegimeId;

DECLARE @totalMov INT = (SELECT COUNT(*) FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'BULK_LOAD_MASSVAC_3');
DECLARE @totalMin BIGINT = (SELECT SUM(CAST(DeltaVacationMin AS BIGINT)) FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'BULK_LOAD_MASSVAC_3');
DECLARE @sinRegimen INT = (SELECT COUNT(*) FROM #rev WHERE LaborRegimeId IS NULL);
DECLARE @sinSaldo INT = (SELECT COUNT(*) FROM #rev r WHERE NOT EXISTS (SELECT 1 FROM HR.tbl_TimeBalances b WHERE b.EmployeeID = r.EmployeeID AND b.LaborRegimeId = r.LaborRegimeId));
DECLARE @positivos INT = (SELECT COUNT(*) FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'BULK_LOAD_MASSVAC_3' AND DeltaVacationMin >= 0);

-- Saldos antes (para verificar)
SELECT b.EmployeeID, b.LaborRegimeId, b.VacationAvailableMin AS Antes, r.Descontado
INTO #chk FROM HR.tbl_TimeBalances b JOIN #rev r ON r.EmployeeID = b.EmployeeID AND r.LaborRegimeId = b.LaborRegimeId;

BEGIN TRAN;
UPDATE b SET b.VacationAvailableMin = b.VacationAvailableMin - r.Descontado, b.LastUpdated = SYSDATETIME()
FROM HR.tbl_TimeBalances b JOIN #rev r ON r.EmployeeID = b.EmployeeID AND r.LaborRegimeId = b.LaborRegimeId;
DECLARE @actualizados INT = @@ROWCOUNT;

INSERT INTO HR.tbl_TimeBalanceMovements (EmployeeID, DeltaVacationMin, DeltaRecoveryMin, MovementAt, SourceModule, SourceTable, SourceID, PerformedByEmpID, Note, LaborRegimeId)
SELECT r.EmployeeID, -r.Descontado, 0, SYSDATETIME(), N'MASSVAC_3_REVERSAL', N'SCRIPT',
       CONCAT(N'REV|MASSVAC_3|', r.EmployeeID, N'|', r.LaborRegimeId), NULL,
       CONCAT(N'Reversión plan masivo #3 (anulado): ', r.Noches, N' descuentos nocturnos erróneos de 1 día'), r.LaborRegimeId
FROM #rev r;
DECLARE @insertados INT = @@ROWCOUNT;

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(140), ok BIT, detalle NVARCHAR(200));
INSERT @checks (prueba, ok, detalle) VALUES
 (N'Todos los movimientos tienen régimen', IIF(@sinRegimen = 0, 1, 0), CAST(@sinRegimen AS NVARCHAR(20))),
 (N'Todos los (empleado, régimen) tienen fila de saldo', IIF(@sinSaldo = 0, 1, 0), CAST(@sinSaldo AS NVARCHAR(20))),
 (N'Todos los movimientos originales son descuentos', IIF(@positivos = 0, 1, 0), CAST(@positivos AS NVARCHAR(20))),
 (N'Saldos actualizados = grupos a revertir', IIF(@actualizados = (SELECT COUNT(*) FROM #rev), 1, 0), CONCAT(@actualizados, N' de ', (SELECT COUNT(*) FROM #rev))),
 (N'Movimientos de reversión = grupos', IIF(@insertados = (SELECT COUNT(*) FROM #rev), 1, 0), CAST(@insertados AS NVARCHAR(20))),
 (N'Cada saldo subió exactamente lo descontado', IIF(NOT EXISTS (SELECT 1 FROM #chk c JOIN HR.tbl_TimeBalances b ON b.EmployeeID = c.EmployeeID AND b.LaborRegimeId = c.LaborRegimeId WHERE b.VacationAvailableMin <> c.Antes - c.Descontado), 1, 0), N''),
 (N'Suma acreditada = suma descontada', IIF((SELECT SUM(CAST(-DeltaVacationMin AS BIGINT)) FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'MASSVAC_3_REVERSAL') = @totalMin, 1, 0), CONCAT(N'minutos: ', @totalMin)),
 (N'Sin duplicados de SourceID en la reversión', IIF(NOT EXISTS (SELECT 1 FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'MASSVAC_3_REVERSAL' GROUP BY SourceID HAVING COUNT(*) > 1), 1, 0), N'');
SELECT n, prueba, ok, detalle FROM @checks;
SELECT @totalMov movimientos_originales, (SELECT COUNT(*) FROM #rev) grupos, @totalMin minutos_descontados, CAST(@totalMin / 480.0 AS DECIMAL(18,1)) dias_descontados;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50374, 'Una verificación falló: todo revertido.', 1; END
IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
