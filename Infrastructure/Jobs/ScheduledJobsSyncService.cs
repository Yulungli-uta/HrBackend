using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Cada minuto alinea el programador de este servidor con HR.tbl_ScheduledJobs: toma los cambios hechos desde otro servidor o
/// directamente en la base de datos (pausa/reanuda tareas y reprograma el cron). Se registra solo cuando Quartz:EnableJobs = true.
/// La primera pasada ocurre a los pocos segundos de arrancar: el horario del código solo es el valor inicial.
/// </summary>
public sealed class ScheduledJobsSyncService : BackgroundService
{
    private static readonly TimeSpan StartupDelay = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan Interval = TimeSpan.FromMinutes(1);

    private readonly IServiceScopeFactory _scopeFactory;
    private readonly ILogger<ScheduledJobsSyncService> _logger;

    public ScheduledJobsSyncService(IServiceScopeFactory scopeFactory, ILogger<ScheduledJobsSyncService> logger)
    {
        _scopeFactory = scopeFactory ?? throw new ArgumentNullException(nameof(scopeFactory));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await Task.Delay(StartupDelay, stoppingToken);
            using var timer = new PeriodicTimer(Interval);
            do
            {
                try
                {
                    await using var scope = _scopeFactory.CreateAsyncScope();
                    await scope.ServiceProvider.GetRequiredService<IScheduledJobsCatalogService>().ApplyAllAsync(stoppingToken);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _logger.LogError(ex, "Falló la sincronización de tareas programadas con la tabla.");
                }
            }
            while (await timer.WaitForNextTickAsync(stoppingToken));
        }
        catch (OperationCanceledException)
        {
            // Apagado normal.
        }
    }
}
