using Microsoft.Data.SqlClient;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Services;

/// <summary>
/// Candado de asistencia basado en <c>sp_getapplock</c> (exclusivo, de sesión) sobre una conexión propia: funciona entre
/// hilos, procesos e instancias del backend que compartan la misma base de datos.
/// </summary>
public sealed class AttendanceProcessingLock : IAttendanceProcessingLock
{
    private const string Resource = "HR_AttendanceProcessing";

    private readonly string _connectionString;
    private readonly ILogger<AttendanceProcessingLock> _logger;

    public AttendanceProcessingLock(IConfiguration configuration, ILogger<AttendanceProcessingLock> logger)
    {
        _connectionString = configuration.GetConnectionString("SqlServerConn")
            ?? throw new InvalidOperationException("Missing connection string: SqlServerConn");
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    public async Task<IAsyncDisposable> AcquireAsync(TimeSpan timeout, CancellationToken ct = default)
    {
        var connection = new SqlConnection(_connectionString);
        try
        {
            await connection.OpenAsync(ct);

            await using var command = connection.CreateCommand();
            command.CommandText =
                "DECLARE @r INT; EXEC @r = sp_getapplock @Resource = @res, @LockMode = 'Exclusive', @LockOwner = 'Session', @LockTimeout = @ms; SELECT @r;";
            command.Parameters.Add(new SqlParameter("@res", Resource));
            command.Parameters.Add(new SqlParameter("@ms", (int)Math.Min(timeout.TotalMilliseconds, int.MaxValue)));
            command.CommandTimeout = (int)timeout.TotalSeconds + 60;

            var result = Convert.ToInt32(await command.ExecuteScalarAsync(ct));
            if (result < 0)
                throw new TimeoutException($"No se pudo obtener el candado de asistencia en {timeout.TotalMinutes:0.#} minutos (otro proceso de asistencia sigue en curso).");

            return new Releaser(connection, _logger);
        }
        catch
        {
            await connection.DisposeAsync();
            throw;
        }
    }

    private sealed class Releaser : IAsyncDisposable
    {
        private readonly SqlConnection _connection;
        private readonly ILogger _logger;
        private bool _released;

        public Releaser(SqlConnection connection, ILogger logger)
        {
            _connection = connection;
            _logger = logger;
        }

        public async ValueTask DisposeAsync()
        {
            if (_released) return;
            _released = true;
            try
            {
                await using var command = _connection.CreateCommand();
                command.CommandText = "EXEC sp_releaseapplock @Resource = @res, @LockOwner = 'Session';";
                command.Parameters.Add(new SqlParameter("@res", Resource));
                await command.ExecuteNonQueryAsync();
            }
            catch (Exception ex)
            {
                // Si falla la liberación explícita, cerrar la conexión también libera el candado de sesión.
                _logger.LogWarning(ex, "No se pudo liberar explícitamente el candado de asistencia; se cierra la conexión.");
            }
            finally
            {
                await _connection.DisposeAsync();
            }
        }
    }
}
