/* =====================================================================
   71_massvac3_revert_00_backup.sql
   Respaldo previo a 71_massvac3_revert_01_apply.sql: saldos y movimientos del plan masivo #3 (anulado).
   No sobrescribe si ya existen.
   ===================================================================== */
SET NOCOUNT ON;
IF OBJECT_ID(N'HR.tbl_TimeBalances_bak_20261127', N'U') IS NULL
    SELECT * INTO HR.tbl_TimeBalances_bak_20261127 FROM HR.tbl_TimeBalances;
IF OBJECT_ID(N'HR.tbl_TimeBalanceMovements_massvac3_bak_20261127', N'U') IS NULL
    SELECT * INTO HR.tbl_TimeBalanceMovements_massvac3_bak_20261127 FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'BULK_LOAD_MASSVAC_3';
SELECT (SELECT COUNT(*) FROM HR.tbl_TimeBalances) saldos_origen, (SELECT COUNT(*) FROM HR.tbl_TimeBalances_bak_20261127) saldos_respaldo,
       (SELECT COUNT(*) FROM HR.tbl_TimeBalanceMovements WHERE SourceModule = N'BULK_LOAD_MASSVAC_3') mov_origen,
       (SELECT COUNT(*) FROM HR.tbl_TimeBalanceMovements_massvac3_bak_20261127) mov_respaldo;
