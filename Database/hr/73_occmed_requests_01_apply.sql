/* =====================================================================
   73_occmed_requests_01_apply.sql  (versión liviana)
   Solicitudes del médico ocupacional (sistema externo): solo las TOTALMENTE aprobadas (médico + jefe) se convierten en un permiso
   REAL de HR.tbl_Permissions; el resto se muestra en la lista leyendo el origen en vivo (nada se copia). Este script solo CREA objetos:
     - Sinónimo  HR.syn_ExtMedicalRequests     -> [utamaticopruebas].[dbo].[tbl_gr_solicitud] (único punto a repuntar al pasar a producción)
     - Tipo de permiso nuevo "Médico ocupacional" en HR.tbl_PermissionTypes (médico, sin cargo a vacaciones, sin aprobación manual).
       Enfermedad y Chequeo Medico NO se tocan (su historia queda intacta).
     - Tabla     HR.tbl_PermissionExternalLinks  vínculo solicitud externa -> permiso (UNO a UNO). Guarda IDs de EMPLEADO (nunca cédulas):
                 el empleado, el jefe y el médico que aprobaron, solo si existen en HR (si no, NULL: no se inventa), y las fechas de cada aprobación.
                 NO se guarda aptitud, diagnóstico, observación ni certificado.
     - Parámetros en HR.tbl_Parameters: OCC_MED_SYNC_MODE (OFF = modo sombra: solo registra lo que crearía; ON = crea permisos),
       OCC_MED_PERMISSION_TYPE_ID (el tipo nuevo), OCC_MED_MAX_DAYS (15), OCC_MED_MAX_RETRO_DAYS (30), OCC_MED_REPROCESS_MAX_DAYS (60)
   La sincronización y la pantalla se construyen en etapas posteriores. Todas las fechas son hora de Ecuador (SYSDATETIME).

   Uso (sqlcmd, con -I: los índices filtrados exigen QUOTED_IDENTIFIER ON):  -v Commit=0  simula y revierte;  -v Commit=1  aplica.
   Aborta con THROW si alguna verificación falla.
   ===================================================================== */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF '$(Commit)' NOT IN ('0','1') THROW 50500, 'Commit debe ser 0 o 1.', 1;
IF OBJECT_ID(N'HR.tbl_PermissionExternalLinks', N'U') IS NOT NULL OR OBJECT_ID(N'HR.syn_ExtMedicalRequests') IS NOT NULL
    THROW 50501, 'Ya existe alguno de los objetos de solicitudes del médico ocupacional.', 1;
IF EXISTS (SELECT 1 FROM HR.tbl_PermissionTypes WHERE Name = N'Médico ocupacional')
    THROW 50504, 'Ya existe el tipo de permiso "Médico ocupacional".', 1;
IF EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name LIKE N'OCC[_]MED[_]%')
    THROW 50505, 'Ya existen parámetros OCC_MED_*.', 1;
IF OBJECT_ID(N'[utamaticopruebas].[dbo].[tbl_gr_solicitud]', N'U') IS NULL
    THROW 50502, 'No se encuentra utamaticopruebas.dbo.tbl_gr_solicitud en este servidor.', 1;

-- Huella de los tipos existentes antes del cambio (para comprobar que no se modificaron)
DECLARE @typesBefore INT = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(TypeID, Name, DeductsFromVacation, RequiresApproval, MaxDays, AttachedFile, LeadTimeHours, IsMedical, IsActive, ISNULL(UpdatedAt, '19000101'))) FROM HR.tbl_PermissionTypes);

BEGIN TRAN;

CREATE SYNONYM HR.syn_ExtMedicalRequests FOR [utamaticopruebas].[dbo].[tbl_gr_solicitud];

-- Tipo de permiso nuevo (la historia de "Enfermedad" no se modifica)
INSERT HR.tbl_PermissionTypes (Name, DeductsFromVacation, RequiresApproval, MaxDays, CreatedAt, AttachedFile, LeadTimeHours, IsMedical, IsActive)
VALUES (N'Médico ocupacional', 0, 0, 15, SYSDATETIME(), 0, 0, 1, 1);
DECLARE @typeId INT = SCOPE_IDENTITY();

CREATE TABLE HR.tbl_PermissionExternalLinks (
    LinkID             BIGINT IDENTITY(1,1) NOT NULL,
    SourceSystem       VARCHAR(30)  NOT NULL CONSTRAINT DF_PermExtLinks_Source DEFAULT ('UTAMATICO'),
    ExternalRequestId  INT          NOT NULL,                    -- CodigoSolicitud del sistema externo
    PermissionID       INT          NOT NULL,                    -- permiso creado en HR
    EmployeeID         INT          NOT NULL,                    -- empleado que recibe el permiso
    BossEmployeeID     INT          NULL,                        -- jefe que aprobó, solo si es empleado de HR (NULL = no identificado; no se inventa)
    BossApprovedAt     DATETIME2    NULL,                        -- fecha de aprobación del jefe en el origen
    MedicalEmployeeID  INT          NULL,                        -- médico que aprobó, solo si es empleado de HR
    MedicalApprovedAt  DATETIME2    NULL,                        -- fecha de validación del médico en el origen
    LastSourceApproved BIT          NOT NULL CONSTRAINT DF_PermExtLinks_Appr DEFAULT (1),  -- 1 = seguía totalmente aprobada en la última lectura
    CreatedAt          DATETIME2    NOT NULL CONSTRAINT DF_PermExtLinks_Created DEFAULT (SYSDATETIME()),
    LastSyncedAt       DATETIME2    NOT NULL CONSTRAINT DF_PermExtLinks_Synced DEFAULT (SYSDATETIME()),
    ReprocessFrom      DATE         NULL,                        -- fechas de asistencia pendientes de reprocesar (NULL = nada pendiente)
    ReprocessTo        DATE         NULL,
    CONSTRAINT PK_PermExtLinks PRIMARY KEY (LinkID),
    CONSTRAINT UQ_PermExtLinks_Source UNIQUE (SourceSystem, ExternalRequestId),
    CONSTRAINT UQ_PermExtLinks_Permission UNIQUE (PermissionID),
    CONSTRAINT FK_PermExtLinks_Permission FOREIGN KEY (PermissionID) REFERENCES HR.tbl_Permissions (PermissionID),
    CONSTRAINT FK_PermExtLinks_Employee FOREIGN KEY (EmployeeID) REFERENCES HR.tbl_Employees (EmployeeID),
    CONSTRAINT FK_PermExtLinks_Boss FOREIGN KEY (BossEmployeeID) REFERENCES HR.tbl_Employees (EmployeeID),
    CONSTRAINT FK_PermExtLinks_Medical FOREIGN KEY (MedicalEmployeeID) REFERENCES HR.tbl_Employees (EmployeeID),
    CONSTRAINT CK_PermExtLinks_Reprocess CHECK ((ReprocessFrom IS NULL AND ReprocessTo IS NULL) OR (ReprocessFrom IS NOT NULL AND ReprocessTo IS NOT NULL AND ReprocessTo >= ReprocessFrom))
);
CREATE INDEX IX_PermExtLinks_Employee ON HR.tbl_PermissionExternalLinks (EmployeeID);
CREATE INDEX IX_PermExtLinks_Reprocess ON HR.tbl_PermissionExternalLinks (ReprocessFrom) WHERE ReprocessFrom IS NOT NULL;

-- Parámetros (modo sombra: OCC_MED_SYNC_MODE = OFF no crea permisos hasta que se active)
INSERT HR.tbl_Parameters (name, Pvalues, Description, DataType, IsActive) VALUES
 (N'OCC_MED_SYNC_MODE',           N'OFF', N'Médico ocupacional: OFF (modo sombra, solo registra lo que crearía) u ON (crea el permiso de las solicitudes totalmente aprobadas)', N'TEXTO', 1),
 (N'OCC_MED_PERMISSION_TYPE_ID',  CAST(@typeId AS NVARCHAR(20)), N'Médico ocupacional: TypeID del tipo de permiso "Médico ocupacional" (los empleados no pueden crearlo ni editarlo a mano)', N'NUMERO', 1),
 (N'OCC_MED_MAX_DAYS',            N'15',  N'Médico ocupacional: máximo de días de una solicitud para convertirse en permiso (más va a revisión)', N'NUMERO', 1),
 (N'OCC_MED_MAX_RETRO_DAYS',      N'30',  N'Médico ocupacional: máximo de días que el inicio puede ser anterior a la fecha de subida de la solicitud (más va a revisión)', N'NUMERO', 1),
 (N'OCC_MED_REPROCESS_MAX_DAYS',  N'60',  N'Médico ocupacional: antigüedad máxima (días) para reprocesar la asistencia automáticamente; más antiguo queda en revisión manual', N'NUMERO', 1);

DECLARE @checks TABLE (n INT IDENTITY(1,1), prueba NVARCHAR(120), ok BIT, detalle NVARCHAR(200));
DECLARE @srcCount INT, @synCount INT;
EXEC sp_executesql N'SELECT @a = COUNT(*) FROM [utamaticopruebas].[dbo].[tbl_gr_solicitud]', N'@a INT OUTPUT', @a = @srcCount OUTPUT;
EXEC sp_executesql N'SELECT @a = COUNT(*) FROM HR.syn_ExtMedicalRequests', N'@a INT OUTPUT', @a = @synCount OUTPUT;
INSERT @checks (prueba, ok, detalle) VALUES
 (N'El sinónimo resuelve a la tabla externa',        IIF(@synCount = @srcCount, 1, 0), CONCAT(@srcCount, N' filas en el origen, ', @synCount, N' vía sinónimo')),
 (N'Existe la tabla de vínculos y está vacía',       IIF(OBJECT_ID(N'HR.tbl_PermissionExternalLinks', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM HR.tbl_PermissionExternalLinks), 1, 0), N''),
 (N'Existen los 2 índices únicos (solicitud y permiso)', IIF((SELECT COUNT(*) FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(N'HR.tbl_PermissionExternalLinks') AND type = 'UQ') = 2, 1, 0), N''),
 (N'Existen las 4 llaves foráneas',                  IIF((SELECT COUNT(*) FROM sys.foreign_keys WHERE parent_object_id = OBJECT_ID(N'HR.tbl_PermissionExternalLinks')) = 4, 1, 0), N''),
 (N'El tipo nuevo existe: médico, sin cargo a vacaciones, sin aprobación manual', IIF(EXISTS (SELECT 1 FROM HR.tbl_PermissionTypes WHERE TypeID = @typeId AND IsMedical = 1 AND DeductsFromVacation = 0 AND RequiresApproval = 0 AND IsActive = 1), 1, 0), CONCAT(N'TypeID ', @typeId)),
 (N'Los tipos de permiso existentes no cambiaron',   IIF(@typesBefore = (SELECT CHECKSUM_AGG(BINARY_CHECKSUM(TypeID, Name, DeductsFromVacation, RequiresApproval, MaxDays, AttachedFile, LeadTimeHours, IsMedical, IsActive, ISNULL(UpdatedAt, '19000101'))) FROM HR.tbl_PermissionTypes WHERE TypeID <> @typeId), 1, 0), N''),
 (N'Se crearon los 5 parámetros (modo sombra OFF)',  IIF((SELECT COUNT(*) FROM HR.tbl_Parameters WHERE name LIKE N'OCC[_]MED[_]%') = 5 AND EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name = N'OCC_MED_SYNC_MODE' AND Pvalues = N'OFF') AND EXISTS (SELECT 1 FROM HR.tbl_Parameters WHERE name = N'OCC_MED_PERMISSION_TYPE_ID' AND Pvalues = CAST(@typeId AS NVARCHAR(20))), 1, 0), N'');
SELECT n, prueba, ok, detalle FROM @checks;
IF EXISTS (SELECT 1 FROM @checks WHERE ok = 0) BEGIN ROLLBACK TRAN; THROW 50503, 'Una verificación falló: todo revertido.', 1; END

IF '$(Commit)' = '1' BEGIN COMMIT TRAN; PRINT 'APLICADO.'; END
ELSE BEGIN ROLLBACK TRAN; PRINT 'SIMULACIÓN: todo revertido (Commit=0).'; END
