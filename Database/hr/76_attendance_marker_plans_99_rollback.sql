/* 76 rollback: elimina la vista y las dos columnas del marcador de planes. Uso (sqlcmd -I). */
SET NOCOUNT ON; SET XACT_ABORT ON;
BEGIN TRAN;
IF OBJECT_ID(N'HR.vw_AttendancePendingPlans', N'V') IS NOT NULL DROP VIEW HR.vw_AttendancePendingPlans;
IF COL_LENGTH('HR.tbl_MassVacationPlan', 'AttendanceProcessed') IS NOT NULL ALTER TABLE HR.tbl_MassVacationPlan DROP COLUMN AttendanceProcessed;
IF COL_LENGTH('HR.tbl_TimePlanning', 'AttendanceProcessed') IS NOT NULL ALTER TABLE HR.tbl_TimePlanning DROP COLUMN AttendanceProcessed;
COMMIT TRAN; PRINT 'REVERSIÓN APLICADA.';
