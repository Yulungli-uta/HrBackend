using Dapper;
using Microsoft.Data.SqlClient;
using WsUtaSystem.Application.DTOs.AttendanceReprocess;
using WsUtaSystem.Application.Interfaces.Repositories;

namespace WsUtaSystem.Infrastructure.Repositories;

public sealed class AttendanceReprocessRepository : IAttendanceReprocessRepository
{
    private const int CommandTimeoutSeconds = 120;
    private static readonly HashSet<string> ValidStates = new(StringComparer.Ordinal) { "OK", "NA", "REVIEW" };

    private readonly string _connectionString;

    public AttendanceReprocessRepository(IConfiguration configuration)
    {
        _connectionString = configuration.GetConnectionString("SqlServerConn")
            ?? throw new InvalidOperationException("Missing connection string: SqlServerConn");
    }

    private SqlConnection NewConnection() => new(_connectionString);

    public async Task<int> CountPendingAsync(CancellationToken ct)
    {
        const string sql = "SELECT COUNT(*) FROM HR.vw_AttendancePendingLeaves WHERE IsPending = 1 AND HasPastDays = 1;";
        await using var connection = NewConnection();
        return await connection.ExecuteScalarAsync<int>(new CommandDefinition(sql, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<IReadOnlyList<PendingAttendanceLeaveDto>> GetPendingAsync(int limit, CancellationToken ct)
    {
        const string sql = @"
SELECT TOP (@Limit)
       SourceType, SourceID AS SourceId, EmployeeID AS EmployeeId, FromDate, ToDate, Fingerprint,
       PendingReason, PastFromDate, PastToDate
FROM HR.vw_AttendancePendingLeaves
WHERE IsPending = 1 AND HasPastDays = 1
ORDER BY ToDate DESC, SourceType, SourceID;";

        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<PendingAttendanceLeaveDto>(
            new CommandDefinition(sql, new { Limit = Math.Clamp(limit, 1, 1000) }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<AttendanceRangeInfoDto> GetRangeInfoAsync(int employeeId, DateTime from, DateTime to, CancellationToken ct)
    {
        const string sql = @"
SELECT
    (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations
      WHERE EmployeeID = @EmployeeId AND WorkDate BETWEEN @From AND @To) AS CalculationRows,
    (SELECT COUNT(DISTINCT WorkDate) FROM HR.tbl_AttendanceCalculations
      WHERE EmployeeID = @EmployeeId AND WorkDate BETWEEN @From AND @To AND ISNULL(RecoveryExecutedMinutes, 0) > 0) AS RecoveryDays,
    CAST(CASE WHEN EXISTS (SELECT 1 FROM HR.tbl_AttendanceCalculations WHERE EmployeeID = @EmployeeId) THEN 1 ELSE 0 END AS bit) AS EmployeeHasAnyCalculation;";

        await using var connection = NewConnection();
        return await connection.QuerySingleAsync<AttendanceRangeInfoDto>(
            new CommandDefinition(sql, new { EmployeeId = employeeId, From = from.Date, To = to.Date }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<int> MarkAsync(string sourceType, int sourceId, string state, string fingerprint, CancellationToken ct)
    {
        if (!ValidStates.Contains(state))
            throw new ArgumentException($"Estado de marcador inválido: {state}", nameof(state));

        // El UPDATE solo aplica si la huella actual de la vista coincide con la que se procesó: si el registro cambió
        // mientras se reprocesaba, no se marca y sigue pendiente para la siguiente corrida.
        var sql = sourceType switch
        {
            "P" => @"UPDATE p SET p.AttendanceProcessed = @Value
                     FROM HR.tbl_Permissions p
                     JOIN HR.vw_AttendancePendingLeaves w ON w.SourceType = 'P' AND w.SourceID = p.PermissionID
                     WHERE p.PermissionID = @Id AND w.Fingerprint = @Fingerprint;",
            "V" => @"UPDATE v SET v.AttendanceProcessed = @Value
                     FROM HR.tbl_Vacations v
                     JOIN HR.vw_AttendancePendingLeaves w ON w.SourceType = 'V' AND w.SourceID = v.VacationID
                     WHERE v.VacationID = @Id AND w.Fingerprint = @Fingerprint;",
            _ => throw new ArgumentException($"Tipo de origen inválido: {sourceType}", nameof(sourceType))
        };

        await using var connection = NewConnection();
        return await connection.ExecuteAsync(new CommandDefinition(
            sql, new { Value = $"{state}:{fingerprint}", Id = sourceId, Fingerprint = fingerprint },
            commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    private const string PlansViewExists = "SELECT CASE WHEN OBJECT_ID(N'HR.vw_AttendancePendingPlans', N'V') IS NULL THEN 0 ELSE 1 END";

    public async Task<IReadOnlyList<PendingAttendancePlanDto>> GetPendingPlansAsync(int limit, CancellationToken ct)
    {
        await using var connection = NewConnection();
        if (await connection.ExecuteScalarAsync<int>(new CommandDefinition(PlansViewExists, cancellationToken: ct)) == 0)
            return Array.Empty<PendingAttendancePlanDto>();

        const string sql = @"
SELECT TOP (@Limit) SourceType, SourceID AS SourceId, Fingerprint, PendingReason, PastFromDate, PastToDate
FROM HR.vw_AttendancePendingPlans
WHERE IsPending = 1 AND HasPastDays = 1
ORDER BY ToDate DESC, SourceType, SourceID;";
        var rows = await connection.QueryAsync<PendingAttendancePlanDto>(
            new CommandDefinition(sql, new { Limit = Math.Clamp(limit, 1, 1000) }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<IReadOnlyList<int>> GetTimePlanEmployeeIdsAsync(int planId, CancellationToken ct)
    {
        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<int>(new CommandDefinition(
            "SELECT DISTINCT EmployeeID FROM HR.tbl_TimePlanningEmployees WHERE PlanID = @PlanId;",
            new { PlanId = planId }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<int> CountRecoveryDaysAnyEmployeeAsync(DateTime from, DateTime to, CancellationToken ct)
    {
        await using var connection = NewConnection();
        return await connection.ExecuteScalarAsync<int>(new CommandDefinition(
            "SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations WHERE WorkDate BETWEEN @From AND @To AND ISNULL(RecoveryExecutedMinutes, 0) > 0;",
            new { From = from.Date, To = to.Date }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<int> MarkPlanAsync(string sourceType, int sourceId, string state, string fingerprint, CancellationToken ct)
    {
        if (!ValidStates.Contains(state))
            throw new ArgumentException($"Estado de marcador inválido: {state}", nameof(state));

        var sql = sourceType switch
        {
            "M" => @"UPDATE m SET m.AttendanceProcessed = @Value
                     FROM HR.tbl_MassVacationPlan m
                     JOIN HR.vw_AttendancePendingPlans w ON w.SourceType = 'M' AND w.SourceID = m.PlanId
                     WHERE m.PlanId = @Id AND w.Fingerprint = @Fingerprint;",
            "T" => @"UPDATE t SET t.AttendanceProcessed = @Value
                     FROM HR.tbl_TimePlanning t
                     JOIN HR.vw_AttendancePendingPlans w ON w.SourceType = 'T' AND w.SourceID = t.PlanID
                     WHERE t.PlanID = @Id AND w.Fingerprint = @Fingerprint;",
            _ => throw new ArgumentException($"Tipo de origen inválido: {sourceType}", nameof(sourceType))
        };

        await using var connection = NewConnection();
        return await connection.ExecuteAsync(new CommandDefinition(
            sql, new { Value = $"{state}:{fingerprint}", Id = sourceId, Fingerprint = fingerprint },
            commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<AttendanceReconciliationResultDto> ReconcileAsync(DateTime from, DateTime to, CancellationToken ct)
    {
        const string sql = @"
SELECT
 (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations c WHERE c.WorkDate BETWEEN @From AND @To AND c.PermissionMinutes > 0 AND ISNULL(c.MedicalLeaveMinutes, 0) = 0
    AND NOT EXISTS (SELECT 1 FROM HR.tbl_Permissions p WHERE p.EmployeeID = c.EmployeeID AND p.Status = 'Approved' AND c.WorkDate BETWEEN CAST(p.StartDate AS date) AND CAST(p.EndDate AS date))) AS OrphanPermissionDays,
 (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations c WHERE c.WorkDate BETWEEN @From AND @To AND c.VacationMinutes > 0
    AND NOT EXISTS (SELECT 1 FROM HR.tbl_Vacations v WHERE v.EmployeeID = c.EmployeeID AND v.IsDeleted = 0 AND v.Status IN ('Planned','Approved','InProgress','Completed') AND c.WorkDate BETWEEN v.StartDate AND v.EndDate)
    AND NOT EXISTS (SELECT 1 FROM HR.tbl_MassVacationPlan m WHERE m.IsDeleted = 0 AND c.WorkDate BETWEEN m.StartDate AND m.EndDate)) AS OrphanVacationDays,
 (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations c WHERE c.WorkDate BETWEEN @From AND @To AND c.RequiredMinutes > 0 AND c.VacationMinutes = 0
    AND EXISTS (SELECT 1 FROM HR.tbl_Vacations v WHERE v.EmployeeID = c.EmployeeID AND v.IsDeleted = 0 AND v.Status IN ('Approved','InProgress','Completed') AND c.WorkDate BETWEEN v.StartDate AND v.EndDate)) AS VacationWithoutEffectDays,
 (SELECT COUNT(*) FROM HR.tbl_AttendanceCalculations c WHERE c.WorkDate BETWEEN @From AND @To AND c.RequiredMinutes > 0 AND c.PermissionMinutes = 0
    AND EXISTS (SELECT 1 FROM HR.tbl_Permissions p WHERE p.EmployeeID = c.EmployeeID AND p.Status = 'Approved' AND c.WorkDate BETWEEN CAST(p.StartDate AS date) AND CAST(p.EndDate AS date) AND p.HourTaken >= 480)) AS PermissionWithoutEffectDays;";

        await using var connection = NewConnection();
        var r = await connection.QuerySingleAsync<AttendanceReconciliationResultDto>(
            new CommandDefinition(sql, new { From = from.Date, To = to.Date }, commandTimeout: 300, cancellationToken: ct));
        r.From = from.Date;
        r.To = to.Date;
        return r;
    }
}
