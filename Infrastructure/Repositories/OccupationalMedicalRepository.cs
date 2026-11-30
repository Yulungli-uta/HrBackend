using Dapper;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using WsUtaSystem.Application.DTOs.OccupationalMedical;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Data;
using WsUtaSystem.Models;

namespace WsUtaSystem.Infrastructure.Repositories;

public sealed class OccupationalMedicalRepository : IOccupationalMedicalRepository
{
    private const string SourceSystem = "UTAMATICO";
    private const int CommandTimeoutSeconds = 120;

    private readonly string _connectionString;
    private readonly AppDbContext _db;

    public OccupationalMedicalRepository(IConfiguration configuration, AppDbContext db)
    {
        _connectionString = configuration.GetConnectionString("SqlServerConn")
            ?? throw new InvalidOperationException("Missing connection string: SqlServerConn");
        _db = db ?? throw new ArgumentNullException(nameof(db));
    }

    private SqlConnection NewConnection() => new(_connectionString);

    public async Task<IReadOnlyList<ExternalMedicalRequestDto>> GetSourceRequestsAsync(CancellationToken ct)
    {
        // Solo lectura sobre el sinónimo. La cédula solo sirve para resolver empleado/jefe/médico: no sale de esta consulta hacia la API.
        const string sql = @"
SELECT s.CodigoSolicitud AS ExternalRequestId, s.Cedula AS IdCard,
       s.FechaSubida AS SubmittedAt, s.FechaValidado AS ValidatedAt, s.FechaInicio AS StartAt, s.FechaFin AS EndAt,
       s.Estado AS MedicalApproved, s.EstadoJefe AS BossApproved, s.FechaJefe AS BossApprovedAt,
       ISNULL(emp.Cnt, 0) AS EmployeeCandidateCount, emp.EmployeeId AS EmployeeId,
       boss.EmployeeId AS BossEmployeeId, med.EmployeeId AS MedicalEmployeeId
FROM HR.syn_ExtMedicalRequests s
OUTER APPLY (SELECT COUNT(*) AS Cnt, MIN(e.EmployeeID) AS EmployeeId
             FROM HR.tbl_People p JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID
             WHERE p.IDCard COLLATE DATABASE_DEFAULT = s.Cedula COLLATE DATABASE_DEFAULT AND e.IsActive = 1) emp
OUTER APPLY (SELECT TOP 1 e.EmployeeID AS EmployeeId
             FROM HR.tbl_People p JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID
             WHERE s.UsuarioJefe IS NOT NULL AND p.IDCard COLLATE DATABASE_DEFAULT = s.UsuarioJefe COLLATE DATABASE_DEFAULT AND e.IsActive = 1
             ORDER BY e.EmployeeID) boss
OUTER APPLY (SELECT TOP 1 e.EmployeeID AS EmployeeId
             FROM HR.tbl_People p JOIN HR.tbl_Employees e ON e.PersonID = p.PersonID
             WHERE s.Usuario IS NOT NULL AND p.IDCard COLLATE DATABASE_DEFAULT = s.Usuario COLLATE DATABASE_DEFAULT AND e.IsActive = 1
             ORDER BY e.EmployeeID) med
ORDER BY s.CodigoSolicitud;";

        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<ExternalMedicalRequestDto>(
            new CommandDefinition(sql, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<IReadOnlyList<OccMedLinkDto>> GetLinksAsync(CancellationToken ct)
    {
        const string sql = @"
SELECT l.LinkID AS LinkId, l.ExternalRequestId, l.PermissionID AS PermissionId, l.EmployeeID AS EmployeeId, l.LastSourceApproved,
       p.Status AS PermissionStatus, p.StartDate, p.EndDate, p.HourTaken, p.Justification
FROM HR.tbl_PermissionExternalLinks l
JOIN HR.tbl_Permissions p ON p.PermissionID = l.PermissionID
WHERE l.SourceSystem = @Source;";

        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<OccMedLinkDto>(
            new CommandDefinition(sql, new { Source = SourceSystem }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<IReadOnlyList<DateTime>> GetHolidaysAsync(DateTime from, DateTime to, CancellationToken ct)
    {
        const string sql = "SELECT CAST(HolidayDate AS date) FROM HR.tbl_Holidays WHERE IsActive = 1 AND HolidayDate >= @From AND HolidayDate < DATEADD(day, 1, @To);";
        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<DateTime>(
            new CommandDefinition(sql, new { From = from.Date, To = to.Date }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<(int Days, int Minutes)> GetAbsenceImpactAsync(int employeeId, DateTime from, DateTime to, CancellationToken ct)
    {
        const string sql = @"
SELECT COUNT(*) AS Days, ISNULL(SUM(AbsentMinutes), 0) AS Minutes
FROM HR.tbl_AttendanceCalculations
WHERE EmployeeID = @EmployeeId AND WorkDate BETWEEN @From AND @To AND RequiredMinutes > 0 AND AbsentMinutes > 0;";

        await using var connection = NewConnection();
        var row = await connection.QuerySingleAsync<(int Days, int Minutes)>(
            new CommandDefinition(sql, new { EmployeeId = employeeId, From = from.Date, To = to.Date }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return row;
    }

    public async Task<int> CreateApprovedPermissionWithLinkAsync(OccMedPermissionData data, CancellationToken ct)
    {
        const string insertLink = @"
INSERT HR.tbl_PermissionExternalLinks
    (SourceSystem, ExternalRequestId, PermissionID, EmployeeID, BossEmployeeID, BossApprovedAt, MedicalEmployeeID, MedicalApprovedAt, LastSourceApproved)
VALUES (@Source, @ExternalRequestId, @PermissionId, @EmployeeId, @BossEmployeeId, @BossApprovedAt, @MedicalEmployeeId, @MedicalApprovedAt, 1);";

        var permissionId = 0;
        var strategy = _db.Database.CreateExecutionStrategy();
        await strategy.ExecuteAsync(async () =>
        {
            _db.ChangeTracker.Clear();
            await using var tx = await _db.Database.BeginTransactionAsync(ct);

            // Por EF para que el interceptor de auditoría registre el alta; CreatedBy queda vacío (lo crea el proceso automático).
            var entity = new Permissions
            {
                EmployeeId = data.EmployeeId,
                PermissionTypeId = data.PermissionTypeId,
                StartDate = data.StartDate,
                EndDate = data.EndDate,
                ChargedToVacation = false,
                HourTaken = data.HourTaken,
                ApprovedBy = data.ApprovedBy,
                ApprovedAt = data.ApprovedAt,
                Justification = data.Justification,
                Status = data.Status
            };
            _db.Set<Permissions>().Add(entity);
            await _db.SaveChangesAsync(ct);
            permissionId = entity.PermissionId;

            await _db.Database.GetDbConnection().ExecuteAsync(new CommandDefinition(insertLink,
                new
                {
                    Source = SourceSystem, data.ExternalRequestId, PermissionId = permissionId, data.EmployeeId,
                    data.BossEmployeeId, data.BossApprovedAt, data.MedicalEmployeeId, data.MedicalApprovedAt
                },
                transaction: tx.GetDbTransaction(), commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));

            await tx.CommitAsync(ct);
        });
        return permissionId;
    }

    public async Task UpdateLinkedPermissionAsync(long linkId, int permissionId, OccMedPermissionData data, CancellationToken ct)
    {
        const string updateLink = @"
UPDATE HR.tbl_PermissionExternalLinks
SET BossEmployeeID = @BossEmployeeId, BossApprovedAt = @BossApprovedAt, MedicalEmployeeID = @MedicalEmployeeId, MedicalApprovedAt = @MedicalApprovedAt,
    LastSourceApproved = @SourceApproved, LastSyncedAt = SYSDATETIME()
WHERE LinkID = @LinkId;";

        var strategy = _db.Database.CreateExecutionStrategy();
        await strategy.ExecuteAsync(async () =>
        {
            _db.ChangeTracker.Clear();
            await using var tx = await _db.Database.BeginTransactionAsync(ct);

            var entity = await _db.Set<Permissions>().FirstOrDefaultAsync(p => p.PermissionId == permissionId, ct)
                ?? throw new KeyNotFoundException($"Permiso {permissionId} vinculado no existe.");

            entity.StartDate = data.StartDate;
            entity.EndDate = data.EndDate;
            entity.HourTaken = data.HourTaken;
            entity.Status = data.Status;
            entity.ApprovedBy = data.ApprovedBy;
            entity.ApprovedAt = data.ApprovedAt;
            entity.Justification = data.Justification;
            await _db.SaveChangesAsync(ct);

            await _db.Database.GetDbConnection().ExecuteAsync(new CommandDefinition(updateLink,
                new { LinkId = linkId, data.BossEmployeeId, data.BossApprovedAt, data.MedicalEmployeeId, data.MedicalApprovedAt, data.SourceApproved },
                transaction: tx.GetDbTransaction(), commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));

            await tx.CommitAsync(ct);
        });
    }

    public async Task TouchLinkAsync(long linkId, CancellationToken ct)
    {
        await using var connection = NewConnection();
        await connection.ExecuteAsync(new CommandDefinition(
            "UPDATE HR.tbl_PermissionExternalLinks SET LastSyncedAt = SYSDATETIME() WHERE LinkID = @LinkId;",
            new { LinkId = linkId }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<bool> IsPermissionLinkedAsync(int permissionId, CancellationToken ct)
    {
        await using var connection = NewConnection();
        return await connection.ExecuteScalarAsync<bool>(new CommandDefinition(
            "SELECT CAST(CASE WHEN EXISTS (SELECT 1 FROM HR.tbl_PermissionExternalLinks WHERE PermissionID = @Id) THEN 1 ELSE 0 END AS bit);",
            new { Id = permissionId }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<IReadOnlyDictionary<int, string>> GetAttendanceStatesAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct)
    {
        if (permissionIds.Count == 0) return new Dictionary<int, string>();
        const string sql = @"
SELECT SourceID AS Id, CASE WHEN IsPending = 1 THEN 'PENDING' ELSE ProcessedState END AS State
FROM HR.vw_AttendancePendingLeaves WHERE SourceType = 'P' AND SourceID IN @Ids;";
        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<(int Id, string State)>(
            new CommandDefinition(sql, new { Ids = permissionIds.Distinct().Take(500).ToArray() }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToDictionary(r => r.Id, r => r.State);
    }

    public async Task<IReadOnlyDictionary<int, int>> GetPermissionOriginsAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct)
    {
        if (permissionIds.Count == 0) return new Dictionary<int, int>();
        const string sql = "SELECT PermissionID AS PermissionId, ExternalRequestId FROM HR.tbl_PermissionExternalLinks WHERE SourceSystem = @Source AND PermissionID IN @Ids;";
        await using var connection = NewConnection();
        var rows = await connection.QueryAsync<(int PermissionId, int ExternalRequestId)>(
            new CommandDefinition(sql, new { Source = SourceSystem, Ids = permissionIds.Distinct().Take(500).ToArray() }, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        return rows.ToDictionary(r => r.PermissionId, r => r.ExternalRequestId);
    }
}
