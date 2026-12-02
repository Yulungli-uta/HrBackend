using WsUtaSystem.Application.DTOs.OccupationalMedical;
using WsUtaSystem.Application.Interfaces.Repositories;
using WsUtaSystem.Application.Interfaces.Services;

namespace WsUtaSystem.Application.Services;

/// <summary>
/// Crea en HR el permiso aprobado cuando la solicitud del médico ocupacional está aprobada por el jefe y por el médico (Estado=1 y EstadoJefe=1).
/// Reglas de integridad: nunca se copian datos clínicos ni la cédula; las solicitudes no aprobadas no se crean (solo se listan en el origen);
/// anomalías (fechas faltantes, rango excesivo, empleado no identificado, muy antiguas) van a revisión y no se crean;
/// si el origen devuelve 0 filas teniendo vínculos, o retira demasiadas aprobaciones a la vez, la pasada se aborta.
/// </summary>
public sealed class OccupationalMedicalSyncService : IOccupationalMedicalSyncService
{
    public const string ModeParameter = "OCC_MED_SYNC_MODE";
    private const string TypeParameter = "OCC_MED_PERMISSION_TYPE_ID";
    private const string MaxDaysParameter = "OCC_MED_MAX_DAYS";
    private const string MaxRetroParameter = "OCC_MED_MAX_RETRO_DAYS";
    private const int MinutesPerWorkDay = 480;
    private const string Tag = "[MED-OCUP]";

    private readonly IOccupationalMedicalRepository _repository;
    private readonly IParametersRepository _parameters;
    private readonly IAppClock _clock;
    private readonly IAttendanceReprocessService _attendanceReprocess;
    private readonly ILogger<OccupationalMedicalSyncService> _logger;

    public OccupationalMedicalSyncService(
        IOccupationalMedicalRepository repository,
        IParametersRepository parameters,
        IAppClock clock,
        IAttendanceReprocessService attendanceReprocess,
        ILogger<OccupationalMedicalSyncService> logger)
    {
        _attendanceReprocess = attendanceReprocess ?? throw new ArgumentNullException(nameof(attendanceReprocess));
        _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        _parameters = parameters ?? throw new ArgumentNullException(nameof(parameters));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _logger = logger ?? throw new ArgumentNullException(nameof(logger));
    }

    public Task<bool> IsLinkedPermissionAsync(int permissionId, CancellationToken ct = default) =>
        _repository.IsPermissionLinkedAsync(permissionId, ct);

    public Task<IReadOnlyDictionary<int, string>> GetAttendanceStatesAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct = default) =>
        _repository.GetAttendanceStatesAsync(permissionIds, ct);

    public Task<IReadOnlyDictionary<int, int>> GetPermissionOriginsAsync(IReadOnlyCollection<int> permissionIds, CancellationToken ct = default) =>
        _repository.GetPermissionOriginsAsync(permissionIds, ct);

    public async Task<IReadOnlyList<OccMedListedRequestDto>> GetListedForEmployeeAsync(int employeeId, CancellationToken ct = default)
    {
        var linked = (await _repository.GetLinksAsync(ct)).Select(l => l.ExternalRequestId).ToHashSet();
        return (await _repository.GetSourceRequestsAsync(ct))
            .Where(s => s.EmployeeCandidateCount == 1 && s.EmployeeId == employeeId
                        && !linked.Contains(s.ExternalRequestId) && !(s.MedicalApproved == true && s.BossApproved == true))
            .OrderByDescending(s => s.SubmittedAt ?? DateTime.MinValue)
            .Take(100)
            .Select(s => new OccMedListedRequestDto
            {
                ExternalRequestId = s.ExternalRequestId,
                EmployeeId = s.EmployeeId,
                StartDate = s.StartAt?.Date,
                EndDate = s.EndAt?.Date,
                SubmittedAt = s.SubmittedAt,
                Reason = s.BossApproved == false ? "BOSS_REJECTED" : s.MedicalApproved == false ? "MEDICAL_REJECTED" : s.BossApproved is null ? "PENDING_BOSS" : "PENDING_MEDICAL"
            }).ToList();
    }

    public async Task<OccMedListedPageDto> GetListedRequestsAsync(int page, int pageSize, CancellationToken ct = default)
    {
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 1, 100);
        var linked = (await _repository.GetLinksAsync(ct)).Select(l => l.ExternalRequestId).ToHashSet();
        var listed = (await _repository.GetSourceRequestsAsync(ct))
            .Where(s => !linked.Contains(s.ExternalRequestId) && !(s.MedicalApproved == true && s.BossApproved == true))
            .OrderByDescending(s => s.SubmittedAt ?? DateTime.MinValue)
            .ThenByDescending(s => s.ExternalRequestId)
            .ToList();
        var items = listed.Skip((page - 1) * pageSize).Take(pageSize).Select(s => new OccMedListedRequestDto
        {
            ExternalRequestId = s.ExternalRequestId,
            EmployeeId = s.EmployeeCandidateCount == 1 ? s.EmployeeId : null,
            StartDate = s.StartAt?.Date,
            EndDate = s.EndAt?.Date,
            SubmittedAt = s.SubmittedAt,
            Reason = s.BossApproved == false ? "BOSS_REJECTED" : s.MedicalApproved == false ? "MEDICAL_REJECTED" : s.BossApproved is null ? "PENDING_BOSS" : "PENDING_MEDICAL"
        }).ToList();
        return new OccMedListedPageDto { Total = listed.Count, Page = page, PageSize = pageSize, Items = items };
    }

    public async Task<OccMedSyncResultDto> RunAsync(OccMedRunRequestDto request, CancellationToken ct = default)
    {
        request ??= new OccMedRunRequestDto();
        if (request.FromDate is { } rf && request.ToDate is { } rt && rt < rf)
            throw new ArgumentException("La fecha desde debe ser menor o igual a la fecha hasta.");
        var write = !request.SimulateOnly
            && (request.Manual || string.Equals((await ReadAsync(ModeParameter, ct))?.Trim(), "ON", StringComparison.OrdinalIgnoreCase));
        var typeId = int.TryParse(await ReadAsync(TypeParameter, ct), out var t) && t > 0 ? t : 8;
        var maxDays = int.TryParse(await ReadAsync(MaxDaysParameter, ct), out var md) && md > 0 ? md : 15;
        var maxRetro = int.TryParse(await ReadAsync(MaxRetroParameter, ct), out var mr) && mr > 0 ? mr : 30;

        var result = new OccMedSyncResultDto
        {
            Mode = write ? "ON" : "OFF",
            FromDate = request.FromDate?.ToDateTime(TimeOnly.MinValue),
            ToDate = request.ToDate?.ToDateTime(TimeOnly.MinValue)
        };
        var source = await _repository.GetSourceRequestsAsync(ct);
        var links = (await _repository.GetLinksAsync(ct)).ToDictionary(l => l.ExternalRequestId);

        // Con rango elegido a mano solo se tocan las solicitudes cuyo período se cruza con él, y el límite de antigüedad se amplía hasta la fecha inicial.
        if (request.FromDate is not null || request.ToDate is not null)
        {
            var rangeFrom = request.FromDate?.ToDateTime(TimeOnly.MinValue) ?? DateTime.MinValue;
            var rangeTo = request.ToDate?.ToDateTime(TimeOnly.MinValue) ?? DateTime.MaxValue;
            source = source
                .Where(s => s.StartAt.HasValue && s.EndAt.HasValue && s.EndAt.Value.Date >= rangeFrom && s.StartAt.Value.Date <= rangeTo)
                .ToList();
            if (request.FromDate is { } fd)
                maxRetro = Math.Max(maxRetro, Math.Min(800, _clock.Today.DayNumber - fd.DayNumber + 1));
        }
        result.SourceRows = source.Count;

        if (source.Count == 0 && links.Count > 0)
        {
            result.Aborted = true;
            result.AbortReason = "El origen devolvió 0 filas pero existen vínculos: no se toca nada.";
            _logger.LogWarning("OCC_MED {Reason}", result.AbortReason);
            return result;
        }

        var today = _clock.Today.ToDateTime(TimeOnly.MinValue);
        var yesterday = today.AddDays(-1);

        var minFrom = source.Where(s => s.StartAt.HasValue).Select(s => s.StartAt!.Value.Date).DefaultIfEmpty(today).Min();
        var maxTo = source.Where(s => s.EndAt.HasValue).Select(s => s.EndAt!.Value.Date).DefaultIfEmpty(today).Max();
        var holidays = (await _repository.GetHolidaysAsync(minFrom, maxTo, ct)).Select(h => h.Date).ToHashSet();

        var plan = new List<(OccMedSyncItemDto Item, ExternalMedicalRequestDto Src, OccMedLinkDto? Link, OccMedPermissionData? Data)>();
        foreach (var s in source)
        {
            links.TryGetValue(s.ExternalRequestId, out var link);
            plan.Add(Decide(s, link, typeId, maxDays, maxRetro, today, holidays));
        }

        // Protección contra retiros masivos (origen mal configurado o consulta incompleta).
        var revokes = plan.Count(p => p.Item.Decision == "REVOKE");
        if (revokes > Math.Max(2, links.Count / 20))
        {
            result.Aborted = true;
            result.AbortReason = $"Se retirarían {revokes} permisos de {links.Count} vinculados (más del 5%): se aborta para revisión manual.";
            _logger.LogWarning("OCC_MED {Reason}", result.AbortReason);
            return result;
        }

        foreach (var (item, src, link, data) in plan)
        {
            ct.ThrowIfCancellationRequested();
            if (src.MedicalApproved == true && src.BossApproved == true) result.FullyApproved++;

            if (data is not null && item.StartDate.HasValue && item.EndDate.HasValue && item.EmployeeId.HasValue)
            {
                var impactTo = item.EndDate.Value.Date > yesterday ? yesterday : item.EndDate.Value.Date;
                if (impactTo >= item.StartDate.Value.Date && item.Decision is "CREATE" or "REAPPROVE" or "UPDATE")
                {
                    var (days, minutes) = await _repository.GetAbsenceImpactAsync(item.EmployeeId.Value, item.StartDate.Value.Date, impactTo, ct);
                    item.AbsenceDaysCovered = days;
                    item.AbsenceMinutesCovered = minutes;
                }
            }

            try
            {
                switch (item.Decision)
                {
                    case "CREATE":
                        if (write) item.PermissionId = await _repository.CreateApprovedPermissionWithLinkAsync(data!, ct);
                        result.Created++;
                        break;
                    case "UPDATE":
                    case "REAPPROVE":
                    case "REVOKE":
                        if (write)
                        {
                            await _repository.UpdateLinkedPermissionAsync(link!.LinkId, link.PermissionId, data!, ct);
                            // Si el origen cambió las fechas, los días del rango anterior que quedan fuera deben recalcularse (el marcador solo ve el rango nuevo).
                            if (item.Decision == "UPDATE" && (link.StartDate.Date != data!.StartDate.Date || link.EndDate.Date != data.EndDate.Date))
                                await _attendanceReprocess.ReprocessRangeAsync(link.EmployeeId, link.StartDate.Date, link.EndDate.Date, "Permiso médico: rango anterior", ct);
                        }
                        if (item.Decision == "UPDATE") result.Updated++;
                        else if (item.Decision == "REAPPROVE") result.Reapproved++;
                        else result.Revoked++;
                        break;
                    case "UNCHANGED": result.Unchanged++; break;
                    case "LISTED_ONLY": result.ListedOnly++; break;
                    default: result.Review++; break;
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                result.Failed++;
                _logger.LogError(ex, "OCC_MED: falló {Decision} de la solicitud {Id}.", item.Decision, item.ExternalRequestId);
            }

            if (item.Reason is not null)
                result.ReasonCounts[item.Reason] = result.ReasonCounts.GetValueOrDefault(item.Reason) + 1;
            if (item.Decision is not ("UNCHANGED" or "LISTED_ONLY"))
                result.Items.Add(item);
        }

        _logger.LogInformation("OCC_MED {Result}", result);
        return result;
    }

    private static (OccMedSyncItemDto, ExternalMedicalRequestDto, OccMedLinkDto?, OccMedPermissionData?) Decide(
        ExternalMedicalRequestDto s, OccMedLinkDto? link, int typeId, int maxDays, int maxRetro, DateTime today, HashSet<DateTime> holidays)
    {
        var item = new OccMedSyncItemDto
        {
            ExternalRequestId = s.ExternalRequestId,
            EmployeeId = s.EmployeeId,
            StartDate = s.StartAt?.Date,
            EndDate = s.EndAt?.Date,
            PermissionId = link?.PermissionId
        };
        var approved = s.MedicalApproved == true && s.BossApproved == true;

        string? NotApprovedReason() =>
            s.BossApproved == false ? "BOSS_REJECTED" :
            s.MedicalApproved == false ? "MEDICAL_REJECTED" :
            s.BossApproved is null ? "PENDING_BOSS" : "PENDING_MEDICAL";

        if (!approved)
        {
            if (link is not null && link.PermissionStatus == "Approved")
            {
                item.Decision = "REVOKE";
                item.Reason = NotApprovedReason();
                return (item, s, link, BuildData(s, link.EmployeeId, typeId, link.StartDate.Date, link.EndDate.Date, link.HourTaken ?? 0, "Rejected", false,
                    $"{Tag} Solicitud N°{s.ExternalRequestId} | Retirado: el origen ya no la aprueba"));
            }
            item.Decision = link is null ? "LISTED_ONLY" : "UNCHANGED";
            item.Reason = NotApprovedReason();
            return (item, s, link, null);
        }

        if (link is null && s.EmployeeCandidateCount != 1)
        {
            item.Decision = "REVIEW";
            item.Reason = s.EmployeeCandidateCount == 0 ? "NO_EMPLOYEE" : "AMBIGUOUS_EMPLOYEE";
            return (item, s, null, null);
        }
        if (s.StartAt is null || s.EndAt is null || s.EndAt.Value.Date < s.StartAt.Value.Date)
        {
            item.Decision = "REVIEW"; item.Reason = "NO_DATES"; return (item, s, link, null);
        }

        var start = s.StartAt.Value.Date;
        var end = s.EndAt.Value.Date;
        var workDays = CountWorkingDays(start, end, holidays);
        if (workDays == 0) { item.Decision = "REVIEW"; item.Reason = "NO_WORKING_DAYS"; return (item, s, link, null); }
        if ((end - start).Days + 1 > maxDays) { item.Decision = "REVIEW"; item.Reason = "TOO_LONG"; return (item, s, link, null); }

        var employeeId = link?.EmployeeId ?? s.EmployeeId!.Value;
        var hours = workDays * MinutesPerWorkDay;
        var text = $"{Tag} Solicitud N°{s.ExternalRequestId}";
        var data = BuildData(s, employeeId, typeId, start, end, hours, "Approved", true, text);

        if (link is null)
        {
            if (start < today.AddDays(-maxRetro)) { item.Decision = "REVIEW"; item.Reason = "TOO_OLD"; return (item, s, null, null); }
            item.Decision = "CREATE";
            return (item, s, null, data);
        }

        if (link.PermissionStatus != "Approved") { item.Decision = "REAPPROVE"; return (item, s, link, data); }
        var changed = link.StartDate.Date != start || link.EndDate.Date != end || link.HourTaken != hours;
        item.Decision = changed ? "UPDATE" : "UNCHANGED";
        return (item, s, link, changed ? data : null);
    }

    private static OccMedPermissionData BuildData(ExternalMedicalRequestDto s, int employeeId, int typeId, DateTime start, DateTime end,
        decimal hours, string status, bool sourceApproved, string justification) => new()
    {
        ExternalRequestId = s.ExternalRequestId,
        EmployeeId = employeeId,
        PermissionTypeId = typeId,
        StartDate = start,
        EndDate = end.AddHours(23).AddMinutes(59),
        HourTaken = hours,
        // Aprobador: el médico si es empleado de HR; si no, el jefe; si ninguno, NULL (no se inventa).
        ApprovedBy = s.MedicalEmployeeId ?? s.BossEmployeeId,
        ApprovedAt = new[] { s.ValidatedAt, s.BossApprovedAt }.Where(d => d.HasValue).Select(d => d!.Value).DefaultIfEmpty().Max() is var m && m != default ? m : null,
        Justification = justification,
        Status = status,
        BossEmployeeId = s.BossEmployeeId,
        BossApprovedAt = s.BossApprovedAt,
        MedicalEmployeeId = s.MedicalEmployeeId,
        MedicalApprovedAt = s.ValidatedAt,
        SourceApproved = sourceApproved
    };

    private static int CountWorkingDays(DateTime from, DateTime to, HashSet<DateTime> holidays)
    {
        var n = 0;
        for (var d = from; d <= to; d = d.AddDays(1))
            if (d.DayOfWeek is not (DayOfWeek.Saturday or DayOfWeek.Sunday) && !holidays.Contains(d)) n++;
        return n;
    }

    private async Task<string?> ReadAsync(string name, CancellationToken ct) =>
        (await _parameters.GetByNameAsync(name, ct)).FirstOrDefault(p => p.IsActive)?.Pvalues;
}
