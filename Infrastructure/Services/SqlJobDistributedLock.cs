using System.Collections.Concurrent;
using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Services;

/// <summary>
/// Candado por sp_getapplock con dueño de sesión: se mantiene una conexión abierta mientras dura la tarea. Si el proceso se cae, la conexión se
/// cierra y SQL Server libera el candado solo (no queda bloqueado para siempre).
/// </summary>
public sealed class SqlJobDistributedLock : IJobDistributedLock
{
    private readonly string _connectionString;
    private readonly ConcurrentDictionary<string, (SqlConnection Connection, string Resource)> _held = new();

    public SqlJobDistributedLock(IConfiguration configuration)
    {
        _connectionString = configuration.GetConnectionString("SqlServerConn")
            ?? throw new InvalidOperationException("Missing connection string: SqlServerConn");
    }

    public async Task<bool> TryAcquireAsync(string ownerId, string resource, CancellationToken ct = default)
    {
        var connection = new SqlConnection(_connectionString);
        try
        {
            await connection.OpenAsync(ct);
            var p = new DynamicParameters();
            p.Add("@Resource", resource);
            p.Add("@LockMode", "Exclusive");
            p.Add("@LockOwner", "Session");
            p.Add("@LockTimeout", 0);
            p.Add("@Result", dbType: DbType.Int32, direction: ParameterDirection.ReturnValue);
            await connection.ExecuteAsync(new CommandDefinition("sp_getapplock", p, commandType: CommandType.StoredProcedure, cancellationToken: ct));
            if (p.Get<int>("@Result") >= 0)
            {
                _held[ownerId] = (connection, resource);
                return true;
            }
        }
        catch
        {
            await connection.DisposeAsync();
            throw;
        }

        await connection.DisposeAsync();
        return false;
    }

    public async Task ReleaseAsync(string ownerId)
    {
        if (!_held.TryRemove(ownerId, out var entry)) return;
        try
        {
            await entry.Connection.ExecuteAsync(new CommandDefinition(
                "sp_releaseapplock", new { Resource = entry.Resource, LockOwner = "Session" }, commandType: CommandType.StoredProcedure));
        }
        finally
        {
            await entry.Connection.DisposeAsync();
        }
    }
}
