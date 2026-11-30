using System.Reflection;
using Quartz;
using WsUtaSystem.Application.DTOs.ScheduledJobs;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Infrastructure.Jobs;

/// <summary>
/// Marca una clase de trabajo como tarea programada configurable. Una tarea NUEVA solo necesita esta clase con el atributo:
/// se registra sola en Quartz (sin horario) y aparece en la pantalla como «disponible» para darla de alta y programarla.
/// Hasta que se le cree su fila en HR.tbl_ScheduledJobs no se ejecuta sola.
/// </summary>
[AttributeUsage(AttributeTargets.Class, AllowMultiple = false, Inherited = false)]
public sealed class ScheduledJobAttribute : Attribute
{
    public ScheduledJobAttribute(string key, string name, string category)
    {
        Key = key;
        Name = name;
        Category = category;
    }

    /// <summary>Clave única del trabajo en Quartz y en HR.tbl_ScheduledJobs.</summary>
    public string Key { get; }
    public string Name { get; }
    public string Category { get; }
    public string Description { get; init; } = "";
    /// <summary>Cron Quartz sugerido; nulo = solo manual.</summary>
    public string? DefaultCron { get; init; }
    public bool IsCritical { get; init; }
    /// <summary>Parámetro ON/OFF de HR.tbl_Parameters que decide si la tarea escribe datos.</summary>
    public string? ModeParameter { get; init; }
    public string? ManualBlockedReason { get; init; }
    public int MinIntervalSeconds { get; init; } = 60;
}

/// <summary>Descubre por reflexión las clases de trabajo marcadas con <see cref="ScheduledJobAttribute"/>.</summary>
public static class ScheduledJobDiscovery
{
    private static readonly Lazy<IReadOnlyList<(Type Type, ScheduledJobAttribute Attribute)>> Cache = new(() =>
        typeof(ScheduledJobAttribute).Assembly.GetTypes()
            .Where(t => !t.IsAbstract && typeof(IJob).IsAssignableFrom(t))
            .Select(t => (Type: t, Attribute: t.GetCustomAttribute<ScheduledJobAttribute>(inherit: false)))
            .Where(x => x.Attribute is not null)
            .Select(x => (x.Type, x.Attribute!))
            .ToList());

    public static IReadOnlyList<(Type Type, ScheduledJobAttribute Attribute)> All => Cache.Value;
}

/// <summary>Definiciones de tareas tomadas de las clases marcadas con el atributo.</summary>
public sealed class AttributeScheduledJobDefinitionProvider : IScheduledJobDefinitionProvider
{
    public IReadOnlyList<ScheduledJobDefinitionDto> GetDefinitions() =>
        ScheduledJobDiscovery.All.Select(x => new ScheduledJobDefinitionDto
        {
            Key = x.Attribute.Key,
            Name = x.Attribute.Name,
            Category = x.Attribute.Category,
            Description = x.Attribute.Description,
            DefaultCron = x.Attribute.DefaultCron,
            IsCritical = x.Attribute.IsCritical,
            ModeParameter = x.Attribute.ModeParameter,
            ManualBlockedReason = x.Attribute.ManualBlockedReason,
            MinIntervalSeconds = x.Attribute.MinIntervalSeconds
        }).ToList();
}
