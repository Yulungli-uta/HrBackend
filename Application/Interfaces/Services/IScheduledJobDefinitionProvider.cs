using WsUtaSystem.Application.DTOs.ScheduledJobs;

namespace WsUtaSystem.Application.Interfaces.Services;

/// <summary>
/// Origen de las definiciones de tareas que se pueden dar de alta (hoy: las clases de trabajo marcadas con el atributo
/// <c>ScheduledJob</c>). Es el punto de extensión para otros orígenes a futuro (p. ej. plantillas de procedimientos SQL).
/// </summary>
public interface IScheduledJobDefinitionProvider
{
    IReadOnlyList<ScheduledJobDefinitionDto> GetDefinitions();
}
