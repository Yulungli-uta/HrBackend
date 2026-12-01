using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using WsUtaSystem.Application.Common;

namespace WsUtaSystem.Middleware;

public class ErrorHandlingMiddleware
{
    private readonly RequestDelegate _next;
    private readonly ILogger<ErrorHandlingMiddleware> _logger;

    public ErrorHandlingMiddleware(RequestDelegate next, ILogger<ErrorHandlingMiddleware> logger)
    { _next = next; _logger = logger; }

    public async Task Invoke(HttpContext ctx)
    {
        try { await _next(ctx); }
        catch (Exception ex) { await HandleAsync(ctx, ex); }
    }

    private async Task HandleAsync(HttpContext ctx, Exception ex)
    {
        // El cliente cerró o recargó la página y abortó la petición: nadie espera respuesta, así que no es un error del servidor.
        // Se registra en nivel informativo, sin pila, y se termina sin escribir respuesta (antes salía como 500 y ERR).
        if (ex is OperationCanceledException && ctx.RequestAborted.IsCancellationRequested)
        {
            _logger.LogInformation("Solicitud cancelada por el cliente en {Method} {Path}. TraceId={TraceId}",
                ctx.Request?.Method, ctx.Request?.Path.Value, ctx.TraceIdentifier);
            return;
        }

        // Timeout de comando SQL: SqlException -2, o cancelación de EF sin que el cliente haya abortado la petición (el timeout llega como TaskCanceledException).
        var isSqlTimeout = ex is SqlException { Number: -2 }
            || (ex is OperationCanceledException && !ctx.RequestAborted.IsCancellationRequested);
        var problem = isSqlTimeout
            ? new ProblemDetails { Title = "La consulta tardó demasiado", Detail = "La base de datos no respondió dentro del tiempo máximo permitido. Intente nuevamente en unos minutos o reduzca el rango de fechas del reporte.", Status = StatusCodes.Status504GatewayTimeout }
            : ToProblem(ex);
        problem.Extensions["traceId"] = ctx.TraceIdentifier;
        // Un rechazo de regla de negocio (4xx) es una respuesta esperada, no un fallo: se registra como aviso y sin pila.
        if ((problem.Status ?? 500) < 500)
            _logger.LogWarning("Solicitud rechazada en {Method} {Path} ({Status}): {Detail}. TraceId={TraceId}",
                ctx.Request?.Method, ctx.Request?.Path.Value, problem.Status, problem.Detail, ctx.TraceIdentifier);
        else
            _logger.LogError(ex, "Error en {Method} {Path}. TraceId={TraceId}", ctx.Request?.Method, ctx.Request?.Path.Value, ctx.TraceIdentifier);
        ctx.Response.ContentType = "application/problem+json";
        ctx.Response.StatusCode = problem.Status ?? StatusCodes.Status500InternalServerError;
        await ctx.Response.WriteAsJsonAsync(problem);
    }

    private static ProblemDetails ToProblem(Exception ex)
    {
        if (ex is DbUpdateException dbex && dbex.InnerException is SqlException sql && (sql.Number == 2601 || sql.Number == 2627))
            return new ProblemDetails { Title = "Registro duplicado", Detail = "Ya existe un registro con los mismos datos. Verifique que no esté duplicado.", Status = StatusCodes.Status409Conflict };
        if (ex is DbUpdateConcurrencyException cex)
            return new ProblemDetails { Title = "Conflicto de concurrencia", Detail = cex.Message, Status = StatusCodes.Status409Conflict };
        if (ex is FluentValidation.ValidationException vex)
        {
            var errors = vex.Errors.GroupBy(e => e.PropertyName).ToDictionary(g => g.Key, g => g.Select(e => e.ErrorMessage).ToArray());
            return new ValidationProblemDetails(errors) { Title = "Solicitud inválida", Status = StatusCodes.Status400BadRequest };
        }
        if (ex is DbUpdateException dbex2)
            return new ProblemDetails { Title = "No se pudo completar la operación", Detail = TranslateSqlDetail(dbex2.InnerException as SqlException), Status = StatusCodes.Status400BadRequest };
        // Rechazo de una regla de negocio (ej. "ya tiene otro turno", "no se puede reasignar
        // un turno cancelado") — es el tipo de excepción que se lanza en toda la aplicación
        // para este propósito. Sin este caso caía al genérico y salía como 500 en vez de un
        // mensaje claro (hallazgo real: reasignación de guardias 2026-09-07).
        // El usuario no tiene el rol de consulta de DINARDAP: 403 con mensaje claro (no un 409/500 genérico).
        if (ex is WsUtaSystem.Application.Common.DinardapForbiddenException dfex)
            return new ProblemDetails { Title = "Sin permiso para consultar DINARDAP", Detail = dfex.Message, Status = StatusCodes.Status403Forbidden };
        // DINARDAP/SENESCYT no respondió: 503 con mensaje claro (una lista vacía parecería "sin títulos").
        if (ex is WsUtaSystem.Application.Common.DinardapUnavailableException duex)
            return new ProblemDetails { Title = "DINARDAP no disponible", Detail = duex.Message, Status = StatusCodes.Status503ServiceUnavailable };
        // Una InvalidOperationException lanzada por el framework (EF, ADO.NET, System.*) trae texto técnico en inglés
        // ("An error occurred while reading a database value...") que nunca debe verse: es un fallo, no una regla de negocio.
        if (IsFrameworkException(ex))
            return new ProblemDetails { Title = "Error inesperado", Detail = "No se pudo completar la operación por un problema interno. Intente nuevamente; si persiste, contacte a soporte técnico.", Status = StatusCodes.Status500InternalServerError };
        if (ex is InvalidOperationException ioex)
            return new ProblemDetails { Title = "No se puede completar la operación", Detail = ioex.Message, Status = StatusCodes.Status409Conflict };
        // BusinessRuleException hereda de Exception (no de InvalidOperationException), así que
        // no entraba al caso anterior y salía como 500 genérico con el mensaje perdido (hallazgo
        // real: número de acción duplicado al ingresar un histórico, 2026-10-13).
        if (ex is BusinessRuleException brex)
            return new ProblemDetails { Title = "No se puede completar la operación", Detail = brex.Message, Status = StatusCodes.Status409Conflict };
        // Parámetro inválido lanzado explícitamente por un servicio con un mensaje pensado para
        // el usuario (ej. fechas de un registro histórico); no es un error inesperado del servidor.
        // ArgumentNullException se excluye: es un fallo de programación, no un mensaje para el usuario.
        if (ex is ArgumentException aex and not ArgumentNullException)
            return new ProblemDetails { Title = "Solicitud inválida", Detail = aex.Message.Replace($" (Parameter '{aex.ParamName}')", string.Empty), Status = StatusCodes.Status400BadRequest };
        return new ProblemDetails { Title = "Error inesperado", Detail = "Ocurrió un error inesperado en el servidor. Contacte a soporte técnico si el problema persiste.", Status = StatusCodes.Status500InternalServerError };
    }

    /// <summary>
    /// true si la excepción nació dentro del framework (no en código de la aplicación): sus mensajes son técnicos y en inglés.
    /// Las reglas de negocio de la aplicación se lanzan desde WsUtaSystem.*, no desde Microsoft.* ni System.*.
    /// </summary>
    private static bool IsFrameworkException(Exception ex)
    {
        if (ex is not (InvalidOperationException or ArgumentException)) return false;
        var ns = ex.TargetSite?.DeclaringType?.Namespace ?? string.Empty;
        return ns.StartsWith("Microsoft.", StringComparison.Ordinal) || ns.StartsWith("System.", StringComparison.Ordinal)
            || ns == "System" || ns == "Microsoft";
    }

    // Traduce errores de SQL Server a mensajes en español sin exponer nombres de tabla/columna
    // (hallazgo informe UTA-DITIC-PS-027-2026, observaciones 18/20/22/26: el detalle crudo de
    // SqlException llegaba tal cual al usuario final, ej. "String or binary data would be
    // truncated in table 'dbUtaSystem.HR.tbl_Audit', column 'UserName'").
    private static string TranslateSqlDetail(SqlException? sql) => sql?.Number switch
    {
        547 => "No se puede completar la operación: el registro está relacionado con otra información del sistema.",
        8152 or 2628 => "Uno de los valores ingresados es demasiado largo para el campo correspondiente.",
        _ => "No se pudo completar la operación. Contacte a soporte técnico si el problema persiste."
    };
}
