using Dapper;
using Microsoft.Data.SqlClient;
using WsUtaSystem.Application.DTOs.ScheduledJobs;
using WsUtaSystem.Application.Interfaces.Repositories;

namespace WsUtaSystem.Infrastructure.Repositories;

/// <summary>Dapper sobre HR.tbl_ScheduledJobs / HR.tbl_ScheduledJobHistory / HR.tbl_JobExecutionLog (infraestructura técnica del programador).</summary>
public sealed class ScheduledJobsRepository : IScheduledJobsRepository
{
    private const int TimeoutSeconds = 60;
    private readonly string _connectionString;

    public ScheduledJobsRepository(IConfiguration configuration)
    {
        _connectionString = configuration.GetConnectionString("SqlServerConn")
            ?? throw new InvalidOperationException("Missing connection string: SqlServerConn");
    }

    private const string SelectColumns = @"
JobID AS JobId, JobKey, Name, Category, Description, CronExpression, TimeZoneId, MinIntervalSeconds, IsEnabled, IsCritical, ModeParameter, ManualBlockedReason,
ActivatedAt, ActivatedBy, DeactivatedAt, DeactivatedBy, DeactivationReason, Observations, NotifyOnFailure, NotifyAfterFailures, NotificationEmails, LastNotifiedAt,
LastRunAt, LastRunStatus, LastRunDurationMs, LastRunError, LastRunSource, LastSuccessAt, ConsecutiveFailures, CreatedAt, UpdatedAt";

    public async Task<IReadOnlyList<ScheduledJobRecord>> GetAllAsync(CancellationToken ct)
    {
        await using var c = new SqlConnection(_connectionString);
        var rows = await c.QueryAsync<ScheduledJobRecord>(new CommandDefinition(
            $"SELECT {SelectColumns} FROM HR.tbl_ScheduledJobs ORDER BY JobID;", commandTimeout: TimeoutSeconds, cancellationToken: ct));
        return rows.ToList();
    }

    public async Task<ScheduledJobRecord?> GetByKeyAsync(string jobKey, CancellationToken ct)
    {
        await using var c = new SqlConnection(_connectionString);
        return await c.QuerySingleOrDefaultAsync<ScheduledJobRecord>(new CommandDefinition(
            $"SELECT {SelectColumns} FROM HR.tbl_ScheduledJobs WHERE JobKey = @Key;", new { Key = jobKey }, commandTimeout: TimeoutSeconds, cancellationToken: ct));
    }

    public async Task<ScheduledJobRecord> CreateAsync(ScheduledJobDefinitionDto def, ScheduledJobCreateDto create, int? userId, CancellationToken ct)
    {
        var name = string.IsNullOrWhiteSpace(create.Name) ? def.Name : create.Name.Trim();
        var cron = string.IsNullOrWhiteSpace(create.CronExpression) ? null : create.CronExpression.Trim();
        var obs = string.IsNullOrWhiteSpace(create.Observations) ? null : create.Observations.Trim();

        await using var c = new SqlConnection(_connectionString);
        await c.OpenAsync(ct);
        await using var tx = (SqlTransaction)await c.BeginTransactionAsync(ct);

        var exists = await c.ExecuteScalarAsync<bool>(new CommandDefinition(
            "SELECT CAST(CASE WHEN EXISTS (SELECT 1 FROM HR.tbl_ScheduledJobs WITH (UPDLOCK, HOLDLOCK) WHERE JobKey = @Key) THEN 1 ELSE 0 END AS bit);",
            new { Key = def.Key }, tx, TimeoutSeconds, cancellationToken: ct));
        if (exists) throw new InvalidOperationException("Esa tarea ya está configurada.");

        var jobId = await c.ExecuteScalarAsync<int>(new CommandDefinition(@"
INSERT HR.tbl_ScheduledJobs (JobKey, Name, Category, Description, CronExpression, MinIntervalSeconds, IsEnabled, IsCritical, ModeParameter, ManualBlockedReason,
                             Observations, ActivatedAt, ActivatedBy, CreatedBy)
OUTPUT inserted.JobID
VALUES (@Key, @Name, @Category, @Description, @Cron, @MinInterval, @Enabled, @Critical, @Mode, @Blocked, @Obs,
        CASE WHEN @Enabled = 1 THEN SYSDATETIME() END, CASE WHEN @Enabled = 1 THEN @User END, @User);",
            new
            {
                Key = def.Key, Name = name, def.Category, Description = def.Description, Cron = cron, MinInterval = def.MinIntervalSeconds, Enabled = create.IsEnabled,
                Critical = def.IsCritical, Mode = def.ModeParameter, Blocked = def.ManualBlockedReason, Obs = obs, User = userId
            }, tx, TimeoutSeconds, cancellationToken: ct));

        await c.ExecuteAsync(new CommandDefinition(
            "INSERT HR.tbl_ScheduledJobHistory (JobID, ChangedBy, FieldName, OldValue, NewValue, Reason) VALUES (@JobId, @User, N'Alta', NULL, @Value, N'Tarea dada de alta desde la pantalla');",
            new { JobId = jobId, User = userId, Value = $"cron={cron ?? "solo manual"}; activa={(create.IsEnabled ? "sí" : "no")}" }, tx, TimeoutSeconds, cancellationToken: ct));

        var created = await c.QuerySingleAsync<ScheduledJobRecord>(new CommandDefinition(
            $"SELECT {SelectColumns} FROM HR.tbl_ScheduledJobs WHERE JobID = @JobId;", new { JobId = jobId }, tx, TimeoutSeconds, cancellationToken: ct));
        await tx.CommitAsync(ct);
        return created;
    }

    public async Task<ScheduledJobRecord> UpdateAsync(string jobKey, ScheduledJobUpdateDto u, int? userId, string concurrencyStamp, CancellationToken ct)
    {
        await using var c = new SqlConnection(_connectionString);
        await c.OpenAsync(ct);
        await using var tx = (SqlTransaction)await c.BeginTransactionAsync(ct);

        var cur = await c.QuerySingleOrDefaultAsync<ScheduledJobRecord>(new CommandDefinition(
            $"SELECT {SelectColumns} FROM HR.tbl_ScheduledJobs WITH (UPDLOCK, ROWLOCK) WHERE JobKey = @Key;",
            new { Key = jobKey }, tx, TimeoutSeconds, cancellationToken: ct))
            ?? throw new KeyNotFoundException("Tarea no encontrada.");

        if (!string.Equals(Stamp(cur), concurrencyStamp, StringComparison.Ordinal))
            throw new InvalidOperationException("La tarea fue modificada por otra persona. Actualice la pantalla y vuelva a intentar.");

        var cron = string.IsNullOrWhiteSpace(u.CronExpression) ? null : u.CronExpression.Trim();
        var emails = string.IsNullOrWhiteSpace(u.NotificationEmails) ? null : u.NotificationEmails.Trim();
        var obs = string.IsNullOrWhiteSpace(u.Observations) ? null : u.Observations.Trim();
        var reason = string.IsNullOrWhiteSpace(u.Reason) ? null : u.Reason.Trim();

        var changes = new List<(string Field, string? Old, string? New)>();
        void Track(string field, string? o, string? n) { if (!string.Equals(o, n, StringComparison.Ordinal)) changes.Add((field, o, n)); }
        Track("CronExpression", cur.CronExpression, cron);
        Track("IsEnabled", cur.IsEnabled ? "1" : "0", u.IsEnabled ? "1" : "0");
        Track("Observations", cur.Observations, obs);
        Track("NotifyOnFailure", cur.NotifyOnFailure ? "1" : "0", u.NotifyOnFailure ? "1" : "0");
        Track("NotifyAfterFailures", cur.NotifyAfterFailures.ToString(), u.NotifyAfterFailures.ToString());
        Track("NotificationEmails", cur.NotificationEmails, emails);

        if (changes.Count == 0)
        {
            await tx.CommitAsync(ct);
            return cur;
        }

        var enabling = !cur.IsEnabled && u.IsEnabled;
        var disabling = cur.IsEnabled && !u.IsEnabled;

        await c.ExecuteAsync(new CommandDefinition(@"
UPDATE HR.tbl_ScheduledJobs
SET CronExpression = @Cron, IsEnabled = @Enabled, Observations = @Obs, NotifyOnFailure = @NotifyFail, NotifyAfterFailures = @NotifyAfter, NotificationEmails = @Emails,
    ActivatedAt = CASE WHEN @Enabling = 1 THEN SYSDATETIME() ELSE ActivatedAt END,
    ActivatedBy = CASE WHEN @Enabling = 1 THEN @User ELSE ActivatedBy END,
    DeactivatedAt = CASE WHEN @Disabling = 1 THEN SYSDATETIME() ELSE DeactivatedAt END,
    DeactivatedBy = CASE WHEN @Disabling = 1 THEN @User ELSE DeactivatedBy END,
    DeactivationReason = CASE WHEN @Disabling = 1 THEN LEFT(@Reason, 300) ELSE DeactivationReason END,
    UpdatedAt = SYSDATETIME(), UpdatedBy = @User
WHERE JobKey = @Key;",
            new
            {
                Key = jobKey, Cron = cron, Enabled = u.IsEnabled, Obs = obs, NotifyFail = u.NotifyOnFailure, NotifyAfter = u.NotifyAfterFailures,
                Emails = emails, Enabling = enabling, Disabling = disabling, User = userId, Reason = reason
            }, tx, TimeoutSeconds, cancellationToken: ct));

        foreach (var (field, o, n) in changes)
        {
            await c.ExecuteAsync(new CommandDefinition(
                "INSERT HR.tbl_ScheduledJobHistory (JobID, ChangedBy, FieldName, OldValue, NewValue, Reason) VALUES (@JobId, @User, @Field, LEFT(@Old, 500), LEFT(@New, 500), LEFT(@Reason, 300));",
                new { cur.JobId, User = userId, Field = field, Old = o, New = n, Reason = reason }, tx, TimeoutSeconds, cancellationToken: ct));
        }

        var updated = await c.QuerySingleAsync<ScheduledJobRecord>(new CommandDefinition(
            $"SELECT {SelectColumns} FROM HR.tbl_ScheduledJobs WHERE JobKey = @Key;", new { Key = jobKey }, tx, TimeoutSeconds, cancellationToken: ct));
        await tx.CommitAsync(ct);
        return updated;
    }

    /// <summary>Sello de concurrencia: cambia solo cuando se edita la configuración (no con cada ejecución).</summary>
    public static string Stamp(ScheduledJobRecord r) => (r.UpdatedAt ?? r.CreatedAt).Ticks.ToString();

    public async Task<ScheduledJobRunOutcome?> RecordRunAsync(string jobKey, DateTime startedAt, string status, int? durationMs, string? errorMessage, string source, int? triggeredBy, CancellationToken ct)
    {
        const string sql = @"
UPDATE HR.tbl_ScheduledJobs
SET LastRunAt = @StartedAt, LastRunStatus = @Status, LastRunDurationMs = @Duration, LastRunError = LEFT(@Error, 500), LastRunSource = @Source, LastRunBy = @By,
    LastEvaluatedAt = SYSDATETIME(),
    LastSuccessAt = CASE WHEN @Success = 1 THEN @StartedAt ELSE LastSuccessAt END,
    ConsecutiveFailures = CASE WHEN @Success = 1 THEN 0 ELSE ConsecutiveFailures + 1 END
OUTPUT inserted.Name AS Name, deleted.ConsecutiveFailures AS PreviousFailures, inserted.ConsecutiveFailures AS ConsecutiveFailures,
       inserted.NotifyOnFailure AS NotifyOnFailure, inserted.NotifyAfterFailures AS NotifyAfterFailures, inserted.NotificationEmails AS NotificationEmails,
       inserted.LastNotifiedAt AS LastNotifiedAt
WHERE JobKey = @Key;";
        await using var c = new SqlConnection(_connectionString);
        return await c.QuerySingleOrDefaultAsync<ScheduledJobRunOutcome>(new CommandDefinition(sql,
            new { Key = jobKey, StartedAt = startedAt, Status = status, Duration = durationMs, Error = errorMessage, Source = source, By = triggeredBy, Success = status == "Success" },
            commandTimeout: TimeoutSeconds, cancellationToken: ct));
    }

    public async Task TouchEvaluatedAsync(string jobKey, CancellationToken ct)
    {
        await using var c = new SqlConnection(_connectionString);
        await c.ExecuteAsync(new CommandDefinition("UPDATE HR.tbl_ScheduledJobs SET LastEvaluatedAt = SYSDATETIME() WHERE JobKey = @Key;",
            new { Key = jobKey }, commandTimeout: TimeoutSeconds, cancellationToken: ct));
    }

    public async Task MarkNotifiedAsync(string jobKey, CancellationToken ct)
    {
        await using var c = new SqlConnection(_connectionString);
        await c.ExecuteAsync(new CommandDefinition("UPDATE HR.tbl_ScheduledJobs SET LastNotifiedAt = SYSDATETIME() WHERE JobKey = @Key;",
            new { Key = jobKey }, commandTimeout: TimeoutSeconds, cancellationToken: ct));
    }

    public async Task<PagedResultDto<ScheduledJobExecutionDto>> GetExecutionsAsync(string jobKey, string? status, DateTime? from, DateTime? to, int page, int pageSize, CancellationToken ct)
    {
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 1, 100);
        // El log mezcla 'DEFAULT.<clave>' (programador) con '<clave>' (manual antiguo): se leen ambos nombres.
        const string where = @"WHERE JobName IN (@Key, 'DEFAULT.' + @Key)
  AND (@Status IS NULL OR Status = @Status)
  AND (@From IS NULL OR StartedAt >= @From)
  AND (@To IS NULL OR StartedAt < DATEADD(day, 1, @To))";
        var args = new { Key = jobKey, Status = string.IsNullOrWhiteSpace(status) ? null : status, From = from?.Date, To = to?.Date, Skip = (page - 1) * pageSize, Take = pageSize };

        await using var c = new SqlConnection(_connectionString);
        var total = await c.ExecuteScalarAsync<int>(new CommandDefinition($"SELECT COUNT(*) FROM HR.tbl_JobExecutionLog {where};", args, commandTimeout: TimeoutSeconds, cancellationToken: ct));
        var items = await c.QueryAsync<ScheduledJobExecutionDto>(new CommandDefinition($@"
SELECT JobLogID AS Id, StartedAt, FinishedAt, Status, Source, TriggeredBy, DurationMs, ResultSummary, ErrorMessage
FROM HR.tbl_JobExecutionLog {where}
ORDER BY StartedAt DESC, JobLogID DESC
OFFSET @Skip ROWS FETCH NEXT @Take ROWS ONLY;", args, commandTimeout: TimeoutSeconds, cancellationToken: ct));
        return new PagedResultDto<ScheduledJobExecutionDto> { Total = total, Page = page, PageSize = pageSize, Items = items.ToList() };
    }

    public async Task<PagedResultDto<ScheduledJobHistoryDto>> GetHistoryAsync(string jobKey, int page, int pageSize, CancellationToken ct)
    {
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 1, 100);
        var args = new { Key = jobKey, Skip = (page - 1) * pageSize, Take = pageSize };
        await using var c = new SqlConnection(_connectionString);
        var total = await c.ExecuteScalarAsync<int>(new CommandDefinition(
            "SELECT COUNT(*) FROM HR.tbl_ScheduledJobHistory h JOIN HR.tbl_ScheduledJobs j ON j.JobID = h.JobID WHERE j.JobKey = @Key;", args, commandTimeout: TimeoutSeconds, cancellationToken: ct));
        var items = await c.QueryAsync<ScheduledJobHistoryDto>(new CommandDefinition(@"
SELECT h.HistoryID AS Id, h.ChangedAt, h.ChangedBy, h.FieldName, h.OldValue, h.NewValue, h.Reason
FROM HR.tbl_ScheduledJobHistory h JOIN HR.tbl_ScheduledJobs j ON j.JobID = h.JobID
WHERE j.JobKey = @Key ORDER BY h.ChangedAt DESC, h.HistoryID DESC
OFFSET @Skip ROWS FETCH NEXT @Take ROWS ONLY;", args, commandTimeout: TimeoutSeconds, cancellationToken: ct));
        return new PagedResultDto<ScheduledJobHistoryDto> { Total = total, Page = page, PageSize = pageSize, Items = items.ToList() };
    }
}
