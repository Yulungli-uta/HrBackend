using Microsoft.AspNetCore.Mvc;
using Quartz;
using WsUtaSystem.Application.DTOs.LegacySync;
using WsUtaSystem.Application.DTOs.ScheduledJobs;
using WsUtaSystem.Application.Interfaces.Services;
using WsUtaSystem.Application.Interfaces.Services.Academic;
using WsUtaSystem.Infrastructure.Security;

namespace WsUtaSystem.Controllers.HR;

/// <summary>
/// Permite disparar manualmente los jobs programados desde el panel de administración.
/// Útil para re-procesar sin esperar la ejecución nocturna.
/// </summary>
[ApiController]
[Route("scheduled-jobs")]
public class ScheduledJobsController : ControllerBase
{
    private readonly IContractExpirationService _contractExpiration;
    private readonly IStudentEnrollmentSyncService _studentSync;
    private readonly IEmployeeProvisioningClient _provisioningClient;
    private readonly IEducationLevelSyncService _educationLevelSync;
    private readonly ILogger<ScheduledJobsController> _logger;
    private readonly ISchedulerFactory? _schedulerFactory;
    private readonly IAttendanceReprocessService _attendanceReprocess;
    private readonly IOccupationalMedicalSyncService _occMedSync;
    private readonly IScheduledJobsCatalogService _catalog;
    private readonly ILegacySyncService _legacySync;

    public ScheduledJobsController(
        IAttendanceReprocessService attendanceReprocess,
        IOccupationalMedicalSyncService occMedSync,
        IScheduledJobsCatalogService catalog,
        ILegacySyncService legacySync,
        IContractExpirationService contractExpiration,
        IStudentEnrollmentSyncService studentSync,
        IEmployeeProvisioningClient provisioningClient,
        IEducationLevelSyncService educationLevelSync,
        ILogger<ScheduledJobsController> logger,
        ISchedulerFactory? schedulerFactory = null)
    {
        _contractExpiration  = contractExpiration  ?? throw new ArgumentNullException(nameof(contractExpiration));
        _studentSync         = studentSync         ?? throw new ArgumentNullException(nameof(studentSync));
        _provisioningClient  = provisioningClient  ?? throw new ArgumentNullException(nameof(provisioningClient));
        _educationLevelSync  = educationLevelSync  ?? throw new ArgumentNullException(nameof(educationLevelSync));
        _logger              = logger              ?? throw new ArgumentNullException(nameof(logger));
        _schedulerFactory    = schedulerFactory;
        _attendanceReprocess = attendanceReprocess ?? throw new ArgumentNullException(nameof(attendanceReprocess));
        _occMedSync          = occMedSync          ?? throw new ArgumentNullException(nameof(occMedSync));
        _catalog             = catalog             ?? throw new ArgumentNullException(nameof(catalog));
        _legacySync          = legacySync          ?? throw new ArgumentNullException(nameof(legacySync));
    }

    /// <summary>Catálogo de tareas programadas: configuración, modo, próxima y última ejecución, y si se pueden ejecutar manualmente.</summary>
    [HttpGet]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<IReadOnlyList<ScheduledJobInfoDto>>> GetJobs(CancellationToken ct) =>
        Ok(await _catalog.GetJobsAsync(ct));

    /// <summary>Tareas que existen en el código y aún no están configuradas (disponibles para «Nueva tarea»).</summary>
    [HttpGet("available")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<IReadOnlyList<ScheduledJobDefinitionDto>>> GetAvailable(CancellationToken ct) =>
        Ok(await _catalog.GetAvailableAsync(ct));

    /// <summary>Da de alta una tarea disponible en el código, con su horario y estado. Queda historial.</summary>
    [HttpPost]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<ScheduledJobInfoDto>> CreateJob([FromBody] ScheduledJobCreateDto dto, CancellationToken ct) =>
        Ok(await _catalog.CreateAsync(dto, ct));

    /// <summary>Modifica en caliente el horario (cron), activa/inactiva y el aviso por correo de una tarea. Queda historial del cambio.</summary>
    [HttpPut("{jobKey}")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<ScheduledJobInfoDto>> UpdateJob([FromRoute] string jobKey, [FromBody] ScheduledJobUpdateDto dto, CancellationToken ct) =>
        Ok(await _catalog.UpdateAsync(jobKey, dto, ct));

    /// <summary>Ejecuciones registradas de una tarea (paginado, más recientes primero).</summary>
    [HttpGet("{jobKey}/executions")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<PagedResultDto<ScheduledJobExecutionDto>>> GetExecutions(
        [FromRoute] string jobKey, [FromQuery] string? status = null, [FromQuery] DateTime? from = null, [FromQuery] DateTime? to = null,
        [FromQuery] int page = 1, [FromQuery] int pageSize = 20, CancellationToken ct = default) =>
        Ok(await _catalog.GetExecutionsAsync(jobKey, status, from, to, page, pageSize, ct));

    /// <summary>Historial de cambios de configuración de una tarea (paginado).</summary>
    [HttpGet("{jobKey}/history")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<PagedResultDto<ScheduledJobHistoryDto>>> GetHistory(
        [FromRoute] string jobKey, [FromQuery] int page = 1, [FromQuery] int pageSize = 20, CancellationToken ct = default) =>
        Ok(await _catalog.GetHistoryAsync(jobKey, page, pageSize, ct));

    /// <summary>Valida un cron y devuelve sus próximas 5 ejecuciones.</summary>
    [HttpGet("cron-preview")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public ActionResult<CronPreviewDto> PreviewCron([FromQuery] string expression) => Ok(_catalog.PreviewCron(expression ?? "", 5));

    /// <summary>
    /// Ejecuta de inmediato un trabajo del catálogo (por su clave). Solo acepta claves del catálogo; el resultado queda en
    /// HR.tbl_JobExecutionLog. Con el modo OFF los trabajos de reproceso y sincronización médica no escriben datos.
    /// </summary>
    [HttpPost("{jobKey}/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<ActionResult<ScheduledJobRunResultDto>> RunJob([FromRoute] string jobKey, CancellationToken ct)
    {
        _logger.LogInformation("Ejecución manual del trabajo {Job}. Usuario={User}", jobKey, User.Identity?.Name ?? "desconocido");
        return Accepted(await _catalog.RunAsync(jobKey, ct));
    }

    /// <summary>
    /// Ejecuta una pasada de la sincronización del médico ocupacional. En manual decide quien pulsa (SimulateOnly: no escribe nada y
    /// devuelve lo que haría); el modo guardado (OCC_MED_SYNC_MODE) solo gobierna la tarea automática.
    /// </summary>
    [HttpPost("occupational-medical-sync/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunOccupationalMedicalSync([FromBody] WsUtaSystem.Application.DTOs.OccupationalMedical.OccMedRunRequestDto? request, CancellationToken ct)
    {
        _logger.LogInformation("Ejecución manual de la sincronización médico ocupacional. Usuario={User}", User.Identity?.Name ?? "desconocido");
        request ??= new WsUtaSystem.Application.DTOs.OccupationalMedical.OccMedRunRequestDto();
        request.Manual = true;
        var result = await _occMedSync.RunAsync(request, ct);
        return Ok(new { result.Mode, result.FromDate, result.ToDate, result.Aborted, result.AbortReason, result.SourceRows, result.Created, result.Updated, result.Reapproved, result.Revoked, result.Unchanged, result.Review, result.Failed, result.RecordsAffected, result.Text, result.Items });
    }

    /// <summary>
    /// Ejecuta una pasada de la sincronización de picadas con el biométrico legado sin pasar por Quartz (sirve también donde los trabajos
    /// están apagados). En manual decide quien pulsa (SimulateOnly): el modo guardado (LEGACY_PUNCH_SYNC_MODE) solo gobierna la tarea automática.
    /// </summary>
    [HttpPost("legacy-sync/punches/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunLegacyPunchSync([FromBody] LegacySyncRunRequestDto? request, CancellationToken ct)
    {
        _logger.LogInformation("Ejecución manual de la sincronización de picadas del legado. Usuario={User}", User.Identity?.Name ?? "desconocido");
        request ??= new LegacySyncRunRequestDto();
        request.Manual = true;
        var result = await _legacySync.SyncPunchesAsync(request, ct);
        return Ok(new { result.Mode, result.FromDate, result.ToDate, result.Summary, result.ReprocessedEmployees, result.ReprocessSkipped, result.ReprocessFailed, Text = result.ToString() });
    }

    /// <summary>
    /// Ejecuta una pasada de la sincronización de permisos y vacaciones con el sistema legado sin pasar por Quartz. En manual decide
    /// quien pulsa (SimulateOnly); el modo guardado (LEGACY_LEAVE_SYNC_MODE) solo gobierna la tarea automática.
    /// </summary>
    [HttpPost("legacy-sync/leaves/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunLegacyLeaveSync([FromBody] LegacySyncRunRequestDto? request, CancellationToken ct)
    {
        _logger.LogInformation("Ejecución manual de la sincronización de permisos del legado. Usuario={User}", User.Identity?.Name ?? "desconocido");
        request ??= new LegacySyncRunRequestDto();
        request.Manual = true;
        var result = await _legacySync.SyncLeavesAsync(request, ct);
        return Ok(new { result.Mode, result.FromDate, result.ToDate, result.Summary, Text = result.ToString() });
    }

    /// <summary>
    /// Permisos y vacaciones cuyo efecto en la asistencia está pendiente de procesar (aprobados, editados, rechazados o
    /// cancelados después de que el cruce de picadas calculó esos días). Muestra el modo vigente (ATT_REPROCESS_MODE),
    /// el total y los primeros registros; no modifica nada.
    /// </summary>
    [HttpGet("attendance-reprocess/pending")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> GetAttendanceReprocessPending([FromQuery] int limit = 100, CancellationToken ct = default)
    {
        var (mode, count, items) = await _attendanceReprocess.GetPendingPreviewAsync(limit, ct);
        return Ok(new { mode, pendingCount = count, items });
    }

    /// <summary>
    /// Dispara de inmediato el reproceso de asistencia pendiente (no espera al ciclo de 5 minutos). Con ATT_REPROCESS_MODE = OFF
    /// solo informa; con ON reprocesa. El resultado queda en el registro de ejecución de trabajos.
    /// </summary>
    [HttpPost("attendance-reprocess/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunAttendanceReprocess(CancellationToken ct)
    {
        _logger.LogInformation("Ejecución manual del reproceso de asistencia. Usuario={User}", User.Identity?.Name ?? "desconocido");

        if (_schedulerFactory is null)
            throw new InvalidOperationException("Los trabajos programados no están habilitados en este entorno (Quartz:EnableJobs).");
        var scheduler = await _schedulerFactory.GetScheduler(ct);
        await scheduler.TriggerJob(new JobKey("AttendanceReprocessJob"), ct);
        return Accepted(new { success = true, message = "El reproceso de asistencia se inició en segundo plano." });
    }

    /// <summary>
    /// Dispara la sincronización masiva de publicaciones científicas en segundo plano (puede tardar varios minutos). El
    /// resultado queda en el registro de ejecución de trabajos y en el log; los docentes importados quedan en revisión.
    /// </summary>
    [HttpPost("publication-sync/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunPublicationSync(CancellationToken ct)
    {
        _logger.LogInformation("Ejecución manual de la sincronización masiva de publicaciones. Usuario={User}", User.Identity?.Name ?? "desconocido");

        if (_schedulerFactory is null)
            throw new InvalidOperationException("Los trabajos programados no están habilitados en este entorno (Quartz:EnableJobs).");
        var scheduler = await _schedulerFactory.GetScheduler(ct);
        await scheduler.TriggerJob(new JobKey("PublicationSyncJob"), ct);
        return Accepted(new { success = true, message = "La sincronización masiva de publicaciones se inició en segundo plano." });
    }

    /// <summary>
    /// Ejecución manual de la sincronización SENESCYT/DINARDAP: sin personId, recorre todos
    /// los empleados activos; con personId, sincroniza solo esa persona (mismo resultado que
    /// el botón "Sincronizar" individual de Formación Académica, expuesto también aquí para
    /// quien prefiera dispararlo desde el panel de Trabajos Programados).
    /// </summary>
    [HttpPost("dinardap-senescyt-sync/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunDinardapSenescytSync([FromQuery] int? personId, CancellationToken ct)
    {
        _logger.LogInformation(
            "Ejecución manual sincronización SENESCYT/DINARDAP. PersonId={PersonId} Usuario={User}",
            personId, User.Identity?.Name ?? "desconocido");

        if (personId.HasValue)
        {
            var resultado = await _educationLevelSync.ConfirmAsync(personId.Value, ct);
            return Ok(new
            {
                success = true,
                message = $"Sincronización completada para 1 persona: {resultado.TitulosCreados} título(s) nuevo(s), {resultado.TitulosOmitidos} ya existente(s).",
                resultado,
            });
        }

        var bulkResult = await _educationLevelSync.SyncActiveEmployeesAsync(ct);
        return Ok(new
        {
            success = true,
            message = $"Sincronización masiva completada: {bulkResult.PersonasProcesadas} persona(s) procesada(s), " +
                       $"{bulkResult.PersonasConError} con error (omitida y continuada), {bulkResult.TitulosCreadosTotal} título(s) nuevo(s) en total.",
            bulkResult,
        });
    }

    /// <summary>
    /// Ejecuta manualmente el proceso de contratos vencidos:
    /// detecta contratos VIGENTES con EndDate anterior a hoy sin addenda activa,
    /// los marca VENCIDO y deshabilita cuentas AD si RequiresAdUserDisable = true.
    /// </summary>
    [HttpPost("contract-expiration/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunContractExpiration(CancellationToken ct)
    {
        _logger.LogInformation(
            "Ejecución manual del proceso de contratos vencidos. Usuario={User}",
            User.Identity?.Name ?? "desconocido");

        var serviceToken = await _provisioningClient.GetServiceTokenAsync(ct) ?? string.Empty;

        var processed = await _contractExpiration.ProcessExpiredContractsAsync(serviceToken, ct);

        return Ok(new
        {
            success  = true,
            message  = processed == 0
                ? "No se encontraron contratos VIGENTES vencidos para procesar."
                : $"Proceso completado: {processed} contrato(s) procesado(s).",
            processed
        });
    }

    /// <summary>
    /// Ejecuta manualmente la sincronización de matrículas de estudiantes:
    /// aprovisiona cuentas AD para nuevos matriculados y deshabilita las de no re-matriculados.
    /// </summary>
    [HttpPost("student-enrollment/run")]
    [RequirePermission("SCHEDULED_JOBS.MANAGE")]
    public async Task<IActionResult> RunStudentEnrollmentSync(
        [FromQuery] string periodCode,
        [FromQuery] string? previousPeriod,
        CancellationToken ct)
    {
        _logger.LogInformation(
            "Ejecución manual sincronización matrícula. PeriodCode={Period} PreviousPeriod={Prev} Usuario={User}",
            periodCode, previousPeriod ?? "(ninguno)", User.Identity?.Name ?? "desconocido");

        if (string.IsNullOrWhiteSpace(periodCode))
            return BadRequest(new { success = false, message = "periodCode es requerido." });

        var serviceToken = await _provisioningClient.GetServiceTokenAsync(ct) ?? string.Empty;

        var provisioned = await _studentSync.SyncPeriodAsync(periodCode, serviceToken, ct);

        int disabled = 0;
        if (!string.IsNullOrWhiteSpace(previousPeriod))
            disabled = await _studentSync.DisableNonReEnrolledAsync(periodCode, previousPeriod, serviceToken, ct);

        return Ok(new
        {
            success    = true,
            message    = $"Sincronización completada: {provisioned} cuenta(s) aprovisionada(s), {disabled} deshabilitada(s).",
            provisioned,
            disabled
        });
    }
}
