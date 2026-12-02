using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Quartz;
using WsUtaSystem.Infrastructure.Jobs;

namespace WsUtaSystem.Infrastructure.DependencyInjection;

/// <summary>
/// Configuración de Quartz.NET para jobs automáticos.
/// Quartz siempre se registra, así toda tarea se puede ejecutar a mano desde la pantalla en cualquier entorno. Quartz:EnableJobs = true solo decide
/// si además corren por horario: con false (desarrollo) no se crea ningún disparador ni se sincroniza el horario, y nada corre solo.
/// Cada tarea se protege por sí misma (procesa solo lo pendiente, sin duplicar) y por un candado entre servidores (JobLockTriggerListener).
/// </summary>
public static class QuartzConfiguration
{
    public static IServiceCollection AddQuartzJobs(this IServiceCollection services, IConfiguration configuration)
    {
        var automatic = configuration.GetValue<bool>("Quartz:EnableJobs");

        services.AddSingleton<WsUtaSystem.Application.Interfaces.Services.IJobDistributedLock, WsUtaSystem.Infrastructure.Services.SqlJobDistributedLock>();

        services.AddQuartz(q =>
        {
            q.UseMicrosoftDependencyInjectionJobFactory();

            // Resumen de la última ejecución y aviso por correo para todas las tareas (sin tocar cada clase de trabajo).
            q.AddJobListener<ScheduledJobRunListener>();

            // Candado entre servidores: una misma tarea no corre a la vez en dos instancias (programada o manual).
            q.AddTriggerListener<JobLockTriggerListener>();
            q.AddJobListener<JobLockReleaseListener>();

            var timeZone = configuration["Time:ZoneId"] ?? "America/Guayaquil";

            // ========================================
            // JOBS DIARIOS DE ASISTENCIA
            // ========================================

            // 1. Cálculo de asistencia diario - 7:00 AM
            // Nota (2026-07-03): se había migrado a SQL Server Agent (ver
            // Database/SqlAgent_DailyAttendanceJob.sql), pero el servicio "SQL Server
            // Agent" está detenido en el servidor y no hay forma inmediata de
            // reactivarlo, así que se revierte a correr desde el backend vía Quartz.
            // Si en algún momento se reactiva SQL Server Agent, volver a comentar este
            // bloque para evitar doble ejecución.
            var dailyAttendanceKey = new JobKey("DailyAttendanceCalculationJob");
            q.AddJob<DailyAttendanceCalculationJob>(opts => opts.StoreDurably().WithIdentity(dailyAttendanceKey));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(dailyAttendanceKey)
                .WithIdentity("DailyAttendanceCalculationTrigger")
                .WithCronSchedule("0 0 7 * * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Ejecuta el cálculo de asistencia diariamente a las 7:00 AM (permite capturar picadas de turnos nocturnos hasta las 06:00)")
                .UsingJobData("TimeZone", timeZone));

            // 2. Contratos vencidos - diariamente a las 2:00 AM
            var contractExpirationKey = new JobKey("DailyContractExpirationJob");
            q.AddJob<DailyContractExpirationJob>(opts => opts.StoreDurably().WithIdentity(contractExpirationKey));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(contractExpirationKey)
                .WithIdentity("DailyContractExpirationTrigger")
                .WithCronSchedule("0 0 2 * * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Detecta contratos VIGENTES vencidos: marca VENCIDO y deshabilita cuentas AD")
                .UsingJobData("TimeZone", timeZone));

            // 3. Sincronización de matrículas de estudiantes — manual/bajo demanda (no hay cron fijo)
            // El PeriodCode y PreviousPeriod se inyectan desde el endpoint manual o se configuran aquí.
            var studentEnrollmentKey = new JobKey("DailyStudentEnrollmentSyncJob");
            q.AddJob<DailyStudentEnrollmentSyncJob>(opts => opts
                .WithIdentity(studentEnrollmentKey)
                .StoreDurably()   // permite dispararlo manualmente sin trigger fijo
                .UsingJobData("PeriodCode", "")
                .UsingJobData("PreviousPeriod", ""));

            // 3b. Sincronización SENESCYT/DINARDAP — manual/bajo demanda (no hay cron fijo
            // todavía: el usuario no ha confirmado la periodicidad deseada). Registrado
            // "durable" para poder dispararlo desde /scheduled-jobs/dinardap-senescyt-sync/run
            // sin necesitar un trigger fijo; agregar un WithCronSchedule aquí el día que se
            // decida una frecuencia automática.
            var dinardapSenescytKey = new JobKey("DinardapSenescytSyncJob");
            q.AddJob<DinardapSenescytSyncJob>(opts => opts
                .WithIdentity(dinardapSenescytKey)
                .StoreDurably());

            // 3c. Sincronización masiva de publicaciones científicas — manual/bajo demanda (sin cron hasta definir periodicidad).
            // Se dispara desde /scheduled-jobs/publication-sync/run.
            var publicationSyncKey = new JobKey("PublicationSyncJob");
            q.AddJob<PublicationSyncJob>(opts => opts
                .WithIdentity(publicationSyncKey)
                .StoreDurably());

            // 4. Acreditacion de vacaciones - Día 1 del mes a las 00:30
            var accrueVacation = new JobKey("MonthlyAccrueVacationBalanceJob");
            q.AddJob<DailyAccrueVacationBalance>(opts => opts.StoreDurably().WithIdentity(accrueVacation));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(accrueVacation)
                .WithIdentity("MonthlyAccrueVacationBalanceTrigger")
                .WithCronSchedule("0 30 0 1 * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Acredita vacaciones mensual el día 1 (acredita el mes anterior)")
                .UsingJobData("TimeZone", timeZone));

            // 5. Transición diaria de planes de vacaciones masivas - 1:00 AM
            // Corre antes del cálculo de asistencia (7:00 AM) para que el cruce de
            // asistencia del día ya vea los planes recién puestos En Ejecución.
            var massVacationTransitionKey = new JobKey("DailyMassVacationPlanTransitionJob");
            q.AddJob<DailyMassVacationPlanTransitionJob>(opts => opts.StoreDurably().WithIdentity(massVacationTransitionKey));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(massVacationTransitionKey)
                .WithIdentity("DailyMassVacationPlanTransitionTrigger")
                .WithCronSchedule("0 0 1 * * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Pasa planes de vacaciones masivas de Planificado a En Ejecución (con descuento de saldo) y de En Ejecución a Finalizado, según fecha")
                .UsingJobData("TimeZone", timeZone));

            // 6. Reproceso de asistencia por cambios tardíos en permisos/vacaciones - cada 5 minutos
            // Con ATT_REPROCESS_MODE = OFF (valor inicial) solo informa los pendientes; con ON reprocesa solo el empleado y
            // las fechas afectadas, bajo el candado único de asistencia (no choca con el cruce de las 07:00).
            var attendanceReprocessKey = new JobKey("AttendanceReprocessJob");
            q.AddJob<AttendanceReprocessJob>(opts => opts.StoreDurably().WithIdentity(attendanceReprocessKey));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(attendanceReprocessKey)
                .WithIdentity("AttendanceReprocessTrigger")
                .WithCronSchedule("0 0/5 * * * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Reprocesa la asistencia de permisos/vacaciones aprobados, editados, rechazados o cancelados después del cálculo")
                .UsingJobData("TimeZone", timeZone));

            // Tareas NUEVAS: cualquier clase de trabajo marcada con [ScheduledJob] que no esté registrada arriba se registra sola (durable, sin horario).
            // No corre hasta que se le crea su fila en HR.tbl_ScheduledJobs desde la pantalla de tareas.
            var manuallyRegistered = new HashSet<Type>
            {
                typeof(DailyAttendanceCalculationJob), typeof(DailyContractExpirationJob), typeof(DailyStudentEnrollmentSyncJob),
                typeof(DinardapSenescytSyncJob), typeof(PublicationSyncJob), typeof(DailyAccrueVacationBalance),
                typeof(DailyMassVacationPlanTransitionJob), typeof(AttendanceReprocessJob), typeof(AttendanceReconciliationJob),
                typeof(OccupationalMedicalSyncJob)
            };
            foreach (var (jobType, attribute) in ScheduledJobDiscovery.All)
            {
                if (manuallyRegistered.Contains(jobType)) continue;
                q.AddJob(jobType, new JobKey(attribute.Key), opts => opts.StoreDurably());
            }

            // Conciliación mensual de asistencia (día 1, 03:00): solo informe, no corrige.
            var attendanceReconcileKey = new JobKey("AttendanceReconciliationJob");
            q.AddJob<AttendanceReconciliationJob>(opts => opts.StoreDurably().WithIdentity(attendanceReconcileKey));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(attendanceReconcileKey)
                .WithIdentity("AttendanceReconciliationTrigger")
                .WithCronSchedule("0 0 3 1 * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Concilia la asistencia contra permisos y vacaciones (solo informe)")
                .UsingJobData("TimeZone", timeZone));

            // Sincronización del médico ocupacional: minutos 15 y 45 de 06:00 a 19:59. Con OCC_MED_SYNC_MODE <> ON solo informa (modo sombra).
            var occMedKey = new JobKey("OccupationalMedicalSyncJob");
            q.AddJob<OccupationalMedicalSyncJob>(opts => opts.StoreDurably().WithIdentity(occMedKey));
            AddTriggerIfAutomatic(q, automatic, opts => opts
                .ForJob(occMedKey)
                .WithIdentity("OccupationalMedicalSyncTrigger")
                .WithCronSchedule("0 15,45 6-19 * * ?", x => x
                    .InTimeZone(TimeZoneInfo.FindSystemTimeZoneById(timeZone)))
                .WithDescription("Crea permisos de HR desde solicitudes del médico ocupacional totalmente aprobadas")
                .UsingJobData("TimeZone", timeZone));
        });

        services.AddQuartzHostedService(q => q.WaitForJobsToComplete = true);

        // Alinea el programador con HR.tbl_ScheduledJobs cada minuto (cron y activa/inactiva editables en caliente).
        if (automatic)
            services.AddHostedService<ScheduledJobsSyncService>();

        return services;
    }

    /// <summary>Registra el disparador por horario solo cuando las tareas automáticas están habilitadas (Quartz:EnableJobs = true).</summary>
    private static void AddTriggerIfAutomatic(IServiceCollectionQuartzConfigurator q, bool automatic, Action<ITriggerConfigurator> configure)
    {
        if (automatic)
            q.AddTrigger(configure);
    }
}
