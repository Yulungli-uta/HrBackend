using Dapper;
using Microsoft.Data.SqlClient;
using WsUtaSystem.Application.DTOs.LegacySync;
using WsUtaSystem.Application.Interfaces.Repositories;

namespace WsUtaSystem.Infrastructure.Repositories;

public sealed class LegacySyncRepository : ILegacySyncRepository
{
    // La lectura remota del legado puede tardar: se deja un margen amplio (la ejecución simultánea la frena el candado del procedimiento).
    private const int CommandTimeoutSeconds = 600;

    private readonly string _connectionString;

    public LegacySyncRepository(IConfiguration configuration)
    {
        _connectionString = configuration.GetConnectionString("SqlServerConn")
            ?? throw new InvalidOperationException("Missing connection string: SqlServerConn");
    }

    public async Task<(LegacyPunchSyncRowDto Summary, IReadOnlyList<LegacyPunchAffectedDto> Affected)> SyncPunchesAsync(DateTime fromDate, DateTime? toDate, bool apply, CancellationToken ct)
    {
        await using var connection = new SqlConnection(_connectionString);
        using var grid = await connection.QueryMultipleAsync(new CommandDefinition(
            "HR.sp_SyncLegacyPunches",
            new { FromDate = fromDate.Date, ToDate = toDate?.Date, Apply = apply },
            commandType: System.Data.CommandType.StoredProcedure,
            commandTimeout: CommandTimeoutSeconds,
            cancellationToken: ct));
        var summary = await grid.ReadSingleAsync<LegacyPunchSyncRowDto>();
        var affected = (await grid.ReadAsync<LegacyPunchAffectedDto>()).ToList();
        return (summary, affected);
    }

    public async Task<LegacyLeaveSyncRowDto> SyncLeavesAsync(DateTime fromDate, DateTime? toDate, bool apply, CancellationToken ct)
    {
        await using var connection = new SqlConnection(_connectionString);
        return await connection.QuerySingleAsync<LegacyLeaveSyncRowDto>(new CommandDefinition(
            "HR.sp_SyncLegacyLeaves",
            new { FromDate = fromDate.Date, ToDate = toDate?.Date, Apply = apply },
            commandType: System.Data.CommandType.StoredProcedure,
            commandTimeout: CommandTimeoutSeconds,
            cancellationToken: ct));
    }
}
