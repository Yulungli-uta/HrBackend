using Microsoft.Extensions.Logging;
using Quartz;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Veta la ejecución de una tarea si otra instancia (otro servidor o el entorno de desarrollo, que comparte la BD) ya la está ejecutando.
/// Aplica a toda ejecución, programada o manual, sin tocar las clases de trabajo. Si el candado no se puede consultar, se veta (falla cerrado).
/// </summary>
public sealed class JobLockTriggerListener : ITriggerListener
{
    private readonly IJobDistributedLock _lock;
    private readonly ILogger<JobLockTriggerListener> _logger;

    public JobLockTriggerListener(IJobDistributedLock jobLock, ILogger<JobLockTriggerListener> logger)
    {
        _lock = jobLock ?? throw new ArgumentNullException(nameof(jobLock));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    public string Name => "JobLockTriggerListener";

    public Task TriggerFired(ITrigger trigger, IJobExecutionContext context, CancellationToken cancellationToken = default) => Task.CompletedTask;

    public async Task<bool> VetoJobExecution(ITrigger trigger, IJobExecutionContext context, CancellationToken cancellationToken = default)
    {
        var jobKey = context.JobDetail.Key.Name;
        try
        {
            if (await _lock.TryAcquireAsync(context.FireInstanceId, $"HR_JOB:{jobKey}", cancellationToken))
                return false;

            _logger.LogWarning("Ejecución de {Job} omitida: otra instancia ya la está ejecutando (candado entre servidores).", jobKey);
            return true;
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            _logger.LogError(ex, "No se pudo consultar el candado de {Job}: la ejecución se omite por seguridad.", jobKey);
            return true;
        }
    }

    public Task TriggerMisfired(ITrigger trigger, CancellationToken cancellationToken = default) => Task.CompletedTask;

    public Task TriggerComplete(ITrigger trigger, IJobExecutionContext context, SchedulerInstruction triggerInstructionCode, CancellationToken cancellationToken = default) => Task.CompletedTask;
}

/// <summary>Libera el candado de la tarea al terminar (con éxito o con error) o si otro control vetó la ejecución.</summary>
public sealed class JobLockReleaseListener : IJobListener
{
    private readonly IJobDistributedLock _lock;

    public JobLockReleaseListener(IJobDistributedLock jobLock)
    {
        _lock = jobLock ?? throw new ArgumentNullException(nameof(jobLock));
    }

    public string Name => "JobLockReleaseListener";

    public Task JobToBeExecuted(IJobExecutionContext context, CancellationToken cancellationToken = default) => Task.CompletedTask;

    public Task JobExecutionVetoed(IJobExecutionContext context, CancellationToken cancellationToken = default) => _lock.ReleaseAsync(context.FireInstanceId);

    public Task JobWasExecuted(IJobExecutionContext context, JobExecutionException? jobException, CancellationToken cancellationToken = default) => _lock.ReleaseAsync(context.FireInstanceId);
}
