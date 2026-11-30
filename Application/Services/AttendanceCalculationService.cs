using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Application.Services;

public class AttendanceCalculationService : IAttendanceCalculationService
{
    /// <summary>Espera máxima del candado de asistencia: otro reproceso suele durar segundos; la tarea de las 07:00, unos 6.</summary>
    private static readonly TimeSpan LockTimeout = TimeSpan.FromMinutes(20);

    private readonly WsUtaSystem.Data.AppDbContext _db;
    private readonly ILogger<AttendanceCalculationService> _logger;
    private readonly IAttendanceProcessingLock _lock;

    public AttendanceCalculationService(
        WsUtaSystem.Data.AppDbContext db,
        ILogger<AttendanceCalculationService> logger,
        IAttendanceProcessingLock attendanceLock)
    {
        _db = db;
        _logger = logger;
        _lock = attendanceLock ?? throw new ArgumentNullException(nameof(attendanceLock));
    }

    public async Task ProcessAttendanceRunRangeAsync(
        DateTime fromDate,
        DateTime toDate,
        int? employeeId = null,
        CancellationToken ct = default)
    {
        _logger.LogInformation(
            "Processing attendance pipeline from {FromDate:yyyy-MM-dd} to {ToDate:yyyy-MM-dd} employeeId={EmployeeId}",
            fromDate,
            toDate,
            employeeId);

        // Candado único: los procedimientos del cruce no son seguros ante ejecuciones simultáneas sobre el mismo día.
        await using var attendanceLock = await _lock.AcquireAsync(LockTimeout, ct);

        var connection = _db.Database.GetDbConnection();
        await using var command = connection.CreateCommand();

        command.CommandText = "HR.sp_ProcessAttendanceRunRange";
        command.CommandType = System.Data.CommandType.StoredProcedure;
        command.CommandTimeout = 3600; // 60 minutos

        command.Parameters.Add(new SqlParameter("@FromDate", fromDate.Date));
        command.Parameters.Add(new SqlParameter("@ToDate", toDate.Date));
        command.Parameters.Add(new SqlParameter("@Debug", false));
        command.Parameters.Add(new SqlParameter("@FilterEmployeeID", (object?)employeeId ?? DBNull.Value));

        if (connection.State != System.Data.ConnectionState.Open)
            await connection.OpenAsync(ct);

        await command.ExecuteNonQueryAsync(ct);

        _logger.LogInformation(
            "Finished attendance pipeline from {FromDate:yyyy-MM-dd} to {ToDate:yyyy-MM-dd}",
            fromDate,
            toDate);
    }

    public async Task ProcessAttendanceRunDateAsync(
        DateTime workDate,
        int? employeeId = null,
        CancellationToken ct = default)
    {
        _logger.LogInformation(
            "Processing attendance pipeline for date {WorkDate:yyyy-MM-dd} employeeId={EmployeeId}",
            workDate,
            employeeId);

        await using var attendanceLock = await _lock.AcquireAsync(LockTimeout, ct);

        var connection = _db.Database.GetDbConnection();
        await using var command = connection.CreateCommand();

        command.CommandText = "HR.sp_ProcessAttendanceRunDate";
        command.CommandType = System.Data.CommandType.StoredProcedure;
        command.CommandTimeout = 3600; // 60 minutos

        command.Parameters.Add(new SqlParameter("@WorkDate", workDate.Date));
        command.Parameters.Add(new SqlParameter("@Debug", false));
        command.Parameters.Add(new SqlParameter("@FilterEmployeeID", (object?)employeeId ?? DBNull.Value));

        if (connection.State != System.Data.ConnectionState.Open)
            await connection.OpenAsync(ct);

        await command.ExecuteNonQueryAsync(ct);

        _logger.LogInformation(
            "Finished attendance pipeline for date {WorkDate:yyyy-MM-dd}",
            workDate);
    }

    [Obsolete("Use ProcessAttendanceRunRangeAsync instead.")]
    public Task ProcessAttendanceRange(
        DateTime fromDate,
        DateTime toDate,
        CancellationToken ct = default)
    {
        return ProcessAttendanceRunRangeAsync(fromDate, toDate, employeeId: null, ct: ct);
    }

    [Obsolete("Legacy method. Use the attendance pipeline instead.")]
    public async Task CalculateRangeAsync(
        DateTime fromDate,
        DateTime toDate,
        int? employeeId = null,
        CancellationToken ct = default)
    {
        _logger.LogInformation(
            "Legacy attendance calculate range from {FromDate:yyyy-MM-dd} to {ToDate:yyyy-MM-dd} for EmployeeID={EmployeeID}",
            fromDate,
            toDate,
            employeeId?.ToString() ?? "All");

        var connection = _db.Database.GetDbConnection();
        await using var command = connection.CreateCommand();

        command.CommandText = "HR.sp_Attendance_CalculateRange";
        command.CommandType = System.Data.CommandType.StoredProcedure;

        command.Parameters.Add(new SqlParameter("@FromDate", fromDate.Date));
        command.Parameters.Add(new SqlParameter("@ToDate", toDate.Date));
        command.Parameters.Add(new SqlParameter("@EmployeeID", (object?)employeeId ?? DBNull.Value));

        if (connection.State != System.Data.ConnectionState.Open)
            await connection.OpenAsync(ct);

        await command.ExecuteNonQueryAsync(ct);
    }

    [Obsolete("Legacy method. Night minutes are now processed inside the attendance pipeline.")]
    public async Task CalculateNightMinutesAsync(
        DateTime fromDate,
        DateTime toDate,
        int? employeeId = null,
        CancellationToken ct = default)
    {
        _logger.LogInformation(
            "Legacy night minutes calculation from {FromDate:yyyy-MM-dd} to {ToDate:yyyy-MM-dd} for EmployeeID={EmployeeID}",
            fromDate,
            toDate,
            employeeId?.ToString() ?? "All");

        var connection = _db.Database.GetDbConnection();
        await using var command = connection.CreateCommand();

        command.CommandText = "HR.sp_Attendance_CalcNightMinutes";
        command.CommandType = System.Data.CommandType.StoredProcedure;

        command.Parameters.Add(new SqlParameter("@FromDate", fromDate.Date));
        command.Parameters.Add(new SqlParameter("@ToDate", toDate.Date));
        command.Parameters.Add(new SqlParameter("@EmployeeID", (object?)employeeId ?? DBNull.Value));

        if (connection.State != System.Data.ConnectionState.Open)
            await connection.OpenAsync(ct);

        await command.ExecuteNonQueryAsync(ct);
    }

    [Obsolete("Legacy method. Justifications are now processed inside the attendance pipeline.")]
    public async Task ProcessApplyJustification(
        DateTime fromDate,
        DateTime toDate,
        int? employeeId = null,
        CancellationToken ct = default)
    {
        _logger.LogInformation(
            "Legacy justifications application from {FromDate:yyyy-MM-dd} to {ToDate:yyyy-MM-dd} for EmployeeID={EmployeeID}",
            fromDate,
            toDate,
            employeeId?.ToString() ?? "All");

        var connection = _db.Database.GetDbConnection();
        await using var command = connection.CreateCommand();

        command.CommandText = "HR.sp_Justifications_Apply";
        command.CommandType = System.Data.CommandType.StoredProcedure;

        command.Parameters.Add(new SqlParameter("@FromDate", fromDate.Date));
        command.Parameters.Add(new SqlParameter("@ToDate", toDate.Date));
        command.Parameters.Add(new SqlParameter("@EmployeeID", (object?)employeeId ?? DBNull.Value));

        if (connection.State != System.Data.ConnectionState.Open)
            await connection.OpenAsync(ct);

        await command.ExecuteNonQueryAsync(ct);
    }

    [Obsolete("Legacy method. Overtime and recovery are now processed inside the attendance pipeline.")]
    public async Task ProcessApplyOvertimeRecovery(
        DateTime fromDate,
        DateTime toDate,
        int? employeeId = null,
        CancellationToken ct = default)
    {
        _logger.LogInformation(
            "Legacy overtime/recovery application from {FromDate:yyyy-MM-dd} to {ToDate:yyyy-MM-dd} for EmployeeID={EmployeeID}",
            fromDate,
            toDate,
            employeeId?.ToString() ?? "All");

        var connection = _db.Database.GetDbConnection();
        await using var command = connection.CreateCommand();

        command.CommandText = "HR.sp_Overtime_Calculate";
        command.CommandType = System.Data.CommandType.StoredProcedure;

        command.Parameters.Add(new SqlParameter("@FromDate", fromDate.Date));
        command.Parameters.Add(new SqlParameter("@ToDate", toDate.Date));
        command.Parameters.Add(new SqlParameter("@EmployeeID", (object?)employeeId ?? DBNull.Value));

        if (connection.State != System.Data.ConnectionState.Open)
            await connection.OpenAsync(ct);

        await command.ExecuteNonQueryAsync(ct);
    }
}