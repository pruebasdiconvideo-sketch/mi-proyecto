USE [MonosyncERP];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

UPDATE dbo.cotizacion_tipo_catalogo
SET prefijo_codigo = CASE codigo
        WHEN N'VENTAS' THEN N'VENT'
        WHEN N'SOPORTE' THEN N'SERV'
    END,
    activo = 1
WHERE codigo IN (N'VENTAS', N'SOPORTE');
GO

IF COL_LENGTH(N'dbo.empresa', N'codigo_empresa') IS NULL
    ALTER TABLE dbo.empresa ADD codigo_empresa NVARCHAR(10) NULL;
GO

UPDATE e
SET codigo_empresa = generated.codigo_empresa
FROM dbo.empresa e
CROSS APPLY (
    SELECT CONVERT(NVARCHAR(10), e.id_empresa) AS id_text
) id_value
CROSS APPLY (
    SELECT CASE
        WHEN LEN(id_value.id_text) < 4
            THEN REPLICATE(N'0', 4 - LEN(id_value.id_text)) + id_value.id_text
        ELSE id_value.id_text
    END AS codigo_empresa
) generated
WHERE NULLIF(LTRIM(RTRIM(e.codigo_empresa)), N'') IS NULL
  AND NOT EXISTS (
      SELECT 1
      FROM dbo.empresa other
      WHERE other.id_empresa <> e.id_empresa
        AND other.codigo_empresa = generated.codigo_empresa
  );

IF EXISTS (
    SELECT 1
    FROM dbo.empresa
    WHERE NULLIF(LTRIM(RTRIM(codigo_empresa)), N'') IS NULL
)
BEGIN
    PRINT N'[AVISO] Hay empresas sin código automático por colisión; asigne un código único antes de cotizar.';
    SELECT id_empresa, razon_social, codigo_empresa
    FROM dbo.empresa
    WHERE NULLIF(LTRIM(RTRIM(codigo_empresa)), N'') IS NULL
    ORDER BY id_empresa;
END;
GO

CREATE OR ALTER TRIGGER dbo.tr_empresa_codigo_automatico
ON dbo.empresa
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    ;WITH generated AS (
        SELECT i.id_empresa,
               CASE
                   WHEN LEN(CONVERT(NVARCHAR(10), i.id_empresa)) < 4
                       THEN REPLICATE(
                           N'0',
                           4 - LEN(CONVERT(NVARCHAR(10), i.id_empresa))
                       ) + CONVERT(NVARCHAR(10), i.id_empresa)
                   ELSE CONVERT(NVARCHAR(10), i.id_empresa)
               END AS codigo_empresa
        FROM inserted i
        WHERE NULLIF(LTRIM(RTRIM(i.codigo_empresa)), N'') IS NULL
    )
    UPDATE e
    SET codigo_empresa = generated.codigo_empresa
    FROM dbo.empresa e
    INNER JOIN generated ON generated.id_empresa = e.id_empresa
    WHERE NOT EXISTS (
        SELECT 1
        FROM dbo.empresa other
        WHERE other.id_empresa <> e.id_empresa
          AND other.codigo_empresa = generated.codigo_empresa
    );
END;
GO

IF OBJECT_ID(N'dbo.cotizacion_usuario_area', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.cotizacion_usuario_area (
        id_persona INT NOT NULL,
        id_tipo INT NOT NULL,
        id_usuario_asignacion INT NULL,
        fecha_asignacion DATETIME2(0) NOT NULL
            CONSTRAINT DF_cotizacion_usuario_area_fecha DEFAULT SYSDATETIME(),
        CONSTRAINT PK_cotizacion_usuario_area PRIMARY KEY (id_persona, id_tipo),
        CONSTRAINT FK_cotizacion_usuario_area_persona
            FOREIGN KEY (id_persona) REFERENCES dbo.persona(id_persona),
        CONSTRAINT FK_cotizacion_usuario_area_tipo
            FOREIGN KEY (id_tipo) REFERENCES dbo.cotizacion_tipo_catalogo(id_tipo)
    );
END;
GO

IF OBJECT_ID(N'dbo.cotizacion_correlativo_empresa_area', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.cotizacion_correlativo_empresa_area (
        id_tipo INT NOT NULL,
        id_empresa INT NOT NULL,
        anio INT NOT NULL,
        ultimo_correlativo INT NOT NULL,
        fecha_actualizacion DATETIME2(0) NOT NULL
            CONSTRAINT DF_cotizacion_corr_emp_area_fecha DEFAULT SYSDATETIME(),
        CONSTRAINT PK_cotizacion_corr_emp_area PRIMARY KEY (id_tipo, id_empresa, anio),
        CONSTRAINT FK_cotizacion_corr_emp_area_tipo
            FOREIGN KEY (id_tipo) REFERENCES dbo.cotizacion_tipo_catalogo(id_tipo),
        CONSTRAINT FK_cotizacion_corr_emp_area_empresa
            FOREIGN KEY (id_empresa) REFERENCES dbo.empresa(id_empresa)
    );
END;
GO

INSERT INTO dbo.cotizacion_usuario_area (id_persona, id_tipo)
SELECT p.id_persona, tc.id_tipo
FROM dbo.persona p
CROSS JOIN dbo.cotizacion_tipo_catalogo tc
WHERE tc.activo = 1
  AND tc.codigo IN (N'VENTAS', N'SOPORTE')
  AND NOT EXISTS (
      SELECT 1
      FROM dbo.empresa_contacto ec
      WHERE ec.id_persona = p.id_persona
  )
  AND NOT EXISTS (
      SELECT 1
      FROM dbo.cotizacion_usuario_area ua
      WHERE ua.id_persona = p.id_persona
  );
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_preview_codigo_v2
    @id_tipo INT,
    @id_empresa INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @anio INT = YEAR(SYSDATETIME());
    DECLARE @prefijo NVARCHAR(20);
    DECLARE @codigo_empresa NVARCHAR(10);
    DECLARE @ultimo INT;

    SELECT @prefijo = tc.prefijo_codigo
    FROM dbo.cotizacion_tipo_catalogo tc
    WHERE tc.id_tipo = @id_tipo
      AND tc.activo = 1
      AND tc.codigo IN (N'VENTAS', N'SOPORTE');

    SELECT @codigo_empresa = UPPER(LTRIM(RTRIM(e.codigo_empresa)))
    FROM dbo.empresa e
    WHERE e.id_empresa = @id_empresa;

    IF @prefijo IS NULL
        THROW 51101, N'El área indicada no está disponible para cotizaciones.', 1;
    IF @codigo_empresa IS NULL OR @codigo_empresa = N''
        THROW 51102, N'La empresa seleccionada no tiene codigo_empresa asignado.', 1;

    SELECT @ultimo = ultimo_correlativo
    FROM dbo.cotizacion_correlativo_empresa_area
    WHERE id_tipo = @id_tipo AND id_empresa = @id_empresa AND anio = @anio;

    IF @ultimo IS NULL
    BEGIN
        DECLARE @base_codigo NVARCHAR(40) =
            @prefijo + N'-' + CONVERT(NVARCHAR(4), @anio) + N'-' + @codigo_empresa;
        SELECT @ultimo = COALESCE(MAX(TRY_CONVERT(INT,
            SUBSTRING(c.codigo, LEN(@base_codigo) + 2, 20))), 0)
        FROM dbo.cotizacion c
        WHERE c.id_tipo = @id_tipo
          AND c.id_empresa = @id_empresa
          AND c.codigo LIKE @base_codigo + N'.%';
    END;

    SET @ultimo = ISNULL(@ultimo, 0) + 1;

    SELECT @prefijo + N'-' + CONVERT(NVARCHAR(4), @anio) + N'-'
           + @codigo_empresa + N'.' + CONVERT(NVARCHAR(10), @ultimo) AS codigo_proximo,
           @codigo_empresa AS codigo_empresa,
           @anio AS anio,
           @ultimo AS proximo_correlativo,
           CAST(NULL AS NVARCHAR(4000)) AS advertencia;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_create_v6
    @id_empresa INT,
    @id_empresa_contacto INT = NULL,
    @id_sucursal INT = NULL,
    @id_tipo INT,
    @id_emisora INT,
    @id_forma_pago INT = NULL,
    @id_garantia INT = NULL,
    @id_plazo_entrega INT = NULL,
    @id_validez INT = NULL,
    @id_cuenta_bancaria INT = NULL,
    @cuentas_adicionales_json NVARCHAR(MAX) = NULL,
    @id_zona_pricing INT = NULL,
    @id_usuario_creador INT,
    @id_vendedor INT = NULL,
    @titulo_documento NVARCHAR(200) = NULL,
    @motivo NVARCHAR(500) = NULL,
    @observaciones NVARCHAR(MAX) = NULL,
    @moneda NVARCHAR(10) = 'PEN',
    @igv_pct DECIMAL(5,2) = 18.00,
    @descuento_global_pct DECIMAL(5,2) = 0.00,
    @detalle_json NVARCHAR(MAX) = NULL,
    @codigo NVARCHAR(40) OUTPUT,
    @id_cotizacion INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM dbo.empresa WHERE id_empresa = @id_empresa)
            THROW 51001, N'La empresa cliente indicada no existe.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.cotizacion_empresa_emisora WHERE id_emisora = @id_emisora AND activo = 1)
            THROW 51002, N'La empresa emisora indicada no existe o está inactiva.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.persona WHERE id_persona = @id_usuario_creador)
            THROW 51004, N'El usuario creador indicado no existe.', 1;
        IF @id_empresa_contacto IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.empresa_contacto
                           WHERE id_empresa_contacto = @id_empresa_contacto AND id_empresa = @id_empresa)
            THROW 51005, N'El contacto indicado no pertenece a la empresa.', 1;
        IF @id_sucursal IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.empresa_sucursal
                           WHERE id_sucursal = @id_sucursal AND id_empresa = @id_empresa)
            THROW 51006, N'La sucursal indicada no pertenece a la empresa.', 1;
        IF @id_vendedor IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.persona WHERE id_persona = @id_vendedor)
            THROW 51007, N'El vendedor indicado no existe.', 1;

        DECLARE @prefijo NVARCHAR(20);
        DECLARE @titulo_tipo NVARCHAR(200);
        DECLARE @codigo_empresa NVARCHAR(10);
        SELECT @prefijo = tc.prefijo_codigo,
               @titulo_tipo = tc.titulo_documento
        FROM dbo.cotizacion_tipo_catalogo tc
        WHERE tc.id_tipo = @id_tipo
          AND tc.activo = 1
          AND tc.codigo IN (N'VENTAS', N'SOPORTE');

        SELECT @codigo_empresa = UPPER(LTRIM(RTRIM(e.codigo_empresa)))
        FROM dbo.empresa e
        WHERE e.id_empresa = @id_empresa;

        IF @prefijo IS NULL
            THROW 51101, N'El área indicada no está disponible para cotizaciones.', 1;
        IF @codigo_empresa IS NULL OR @codigo_empresa = N''
            THROW 51102, N'La empresa no tiene codigo_empresa asignado.', 1;

        DECLARE @anio INT = YEAR(SYSDATETIME());
        DECLARE @anioTexto NVARCHAR(4) = CONVERT(NVARCHAR(4), @anio);
        DECLARE @ultimo INT;
        DECLARE @correlativo INT;
        DECLARE @codigo_generado NVARCHAR(40);

        SELECT @ultimo = ultimo_correlativo
        FROM dbo.cotizacion_correlativo_empresa_area WITH (UPDLOCK, HOLDLOCK)
        WHERE id_tipo = @id_tipo AND id_empresa = @id_empresa AND anio = @anio;

        IF @ultimo IS NULL
        BEGIN
            DECLARE @base_codigo NVARCHAR(40) =
                @prefijo + N'-' + @anioTexto + N'-' + @codigo_empresa;
            SELECT @ultimo = COALESCE(MAX(TRY_CONVERT(INT,
                SUBSTRING(c.codigo, LEN(@base_codigo) + 2, 20))), 0)
            FROM dbo.cotizacion c
            WHERE c.id_tipo = @id_tipo
              AND c.id_empresa = @id_empresa
              AND c.codigo LIKE @base_codigo + N'.%';

            SET @correlativo = ISNULL(@ultimo, 0) + 1;
            INSERT INTO dbo.cotizacion_correlativo_empresa_area
                (id_tipo, id_empresa, anio, ultimo_correlativo, fecha_actualizacion)
            VALUES
                (@id_tipo, @id_empresa, @anio, @correlativo, SYSDATETIME());
        END
        ELSE
        BEGIN
            SET @correlativo = @ultimo + 1;
            UPDATE dbo.cotizacion_correlativo_empresa_area
            SET ultimo_correlativo = @correlativo,
                fecha_actualizacion = SYSDATETIME()
            WHERE id_tipo = @id_tipo AND id_empresa = @id_empresa AND anio = @anio;
        END;

        SET @codigo_generado = @prefijo + N'-' + @anioTexto + N'-'
            + @codigo_empresa + N'.' + CONVERT(NVARCHAR(10), @correlativo);

        DECLARE @snap_forma_pago NVARCHAR(500) = NULL;
        DECLARE @snap_garantia NVARCHAR(500) = NULL;
        DECLARE @snap_plazo NVARCHAR(500) = NULL;
        DECLARE @snap_validez NVARCHAR(500) = NULL;
        DECLARE @snap_cuenta NVARCHAR(MAX) = NULL;

        IF @id_forma_pago IS NOT NULL
            SELECT @snap_forma_pago = descripcion FROM dbo.cotizacion_forma_pago WHERE id_forma_pago = @id_forma_pago;
        IF @id_garantia IS NOT NULL
            SELECT @snap_garantia = descripcion FROM dbo.cotizacion_garantia WHERE id_garantia = @id_garantia;
        IF @id_plazo_entrega IS NOT NULL
            SELECT @snap_plazo = descripcion FROM dbo.cotizacion_plazo_entrega WHERE id_plazo = @id_plazo_entrega;
        IF @id_validez IS NOT NULL
            SELECT @snap_validez = descripcion FROM dbo.cotizacion_validez WHERE id_validez = @id_validez;
        IF @id_cuenta_bancaria IS NOT NULL
            SELECT @snap_cuenta = banco + N' - Cuenta: ' + numero_cuenta
                + CASE WHEN cci IS NOT NULL THEN N' - CCI: ' + cci ELSE N'' END
            FROM dbo.cotizacion_cuenta_bancaria WHERE id_cuenta = @id_cuenta_bancaria;

        IF @cuentas_adicionales_json IS NOT NULL AND ISJSON(@cuentas_adicionales_json) = 1
        BEGIN
            DECLARE @extra_snap NVARCHAR(MAX) = N'';
            SELECT @extra_snap = @extra_snap +
                (SELECT banco + N' - Cuenta: ' + numero_cuenta
                    + CASE WHEN cci IS NOT NULL THEN N' - CCI: ' + cci ELSE N'' END + CHAR(13) + CHAR(10)
                 FROM dbo.cotizacion_cuenta_bancaria
                 WHERE id_cuenta IN (
                    SELECT DISTINCT TRY_CONVERT(INT, [value])
                    FROM OPENJSON(@cuentas_adicionales_json)
                 )
                 FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)');
            IF LEN(@extra_snap) > 0
                SET @snap_cuenta = ISNULL(@snap_cuenta + CHAR(13) + CHAR(10), N'') + @extra_snap;
        END;

        INSERT INTO dbo.cotizacion (
            codigo, version_numero, id_empresa, id_empresa_contacto, id_sucursal,
            id_tipo, id_emisora, id_forma_pago, id_garantia, id_plazo_entrega,
            id_validez, id_cuenta_bancaria, cuentas_adicionales_json, id_zona_pricing,
            id_usuario_creador, id_vendedor, fecha_creacion, titulo_documento,
            motivo, observaciones, snapshot_forma_pago, snapshot_garantia,
            snapshot_plazo_entrega, snapshot_validez, snapshot_cuenta_bancaria,
            descuento_global_pct, igv_pct, moneda, estado, origen
        ) VALUES (
            @codigo_generado, 1, @id_empresa, @id_empresa_contacto, @id_sucursal,
            @id_tipo, @id_emisora, @id_forma_pago, @id_garantia, @id_plazo_entrega,
            @id_validez, @id_cuenta_bancaria, @cuentas_adicionales_json, @id_zona_pricing,
            @id_usuario_creador, @id_vendedor, SYSDATETIME(), COALESCE(@titulo_documento, @titulo_tipo),
            @motivo, @observaciones, @snap_forma_pago, @snap_garantia,
            @snap_plazo, @snap_validez, @snap_cuenta,
            @descuento_global_pct, @igv_pct, @moneda, 'BORRADOR', 'MANUAL'
        );

        SET @id_cotizacion = CONVERT(INT, SCOPE_IDENTITY());
        SET @codigo = @codigo_generado;

        IF @detalle_json IS NOT NULL AND ISJSON(@detalle_json) = 1
        BEGIN
            INSERT INTO dbo.cotizacion_detalle (
                id_cotizacion, orden, id_producto_catalogo, codigo, descripcion,
                cantidad, unidad_medida, precio_unitario, descuento_pct,
                descuento_monto, subtotal, afecto_igv, id_zona_pricing
            )
            SELECT
                @id_cotizacion,
                ROW_NUMBER() OVER (ORDER BY TRY_CONVERT(INT, d.[key])),
                TRY_CONVERT(INT, JSON_VALUE(d.[value], '$.id_producto_catalogo')),
                JSON_VALUE(d.[value], '$.codigo'),
                JSON_VALUE(d.[value], '$.descripcion'),
                ISNULL(TRY_CONVERT(DECIMAL(10,2), JSON_VALUE(d.[value], '$.cantidad')), 1),
                ISNULL(JSON_VALUE(d.[value], '$.unidad_medida'), 'UND'),
                ISNULL(TRY_CONVERT(DECIMAL(12,2), JSON_VALUE(d.[value], '$.precio_unitario')), 0),
                ISNULL(TRY_CONVERT(DECIMAL(5,2), JSON_VALUE(d.[value], '$.descuento_pct')), 0),
                0, 0,
                ISNULL(TRY_CONVERT(BIT, JSON_VALUE(d.[value], '$.afecto_igv')), 1),
                TRY_CONVERT(INT, JSON_VALUE(d.[value], '$.id_zona_pricing'))
            FROM OPENJSON(@detalle_json) d;

            UPDATE dbo.cotizacion_detalle
            SET descuento_monto = ROUND(cantidad * precio_unitario * descuento_pct / 100.0, 2),
                subtotal = ROUND(cantidad * precio_unitario * (1 - descuento_pct / 100.0), 2)
            WHERE id_cotizacion = @id_cotizacion;
        END;

        EXEC dbo.sp_cotizacion_calcular_totales
            @id_cotizacion = @id_cotizacion,
            @retornar_resultado = 0;

        INSERT INTO dbo.cotizacion_historial_estado (
            id_cotizacion, estado_anterior, estado_nuevo, id_usuario, motivo,
            tipo_evento, origen_evento, fecha_cambio
        ) VALUES (
            @id_cotizacion, '', 'BORRADOR', @id_usuario_creador,
            N'Creación de cotización ' + @codigo_generado,
            'CREACION', 'MANUAL', SYSDATETIME()
        );

        BEGIN TRY
            DECLARE @correo_creador NVARCHAR(100);
            SELECT @correo_creador = correo
            FROM dbo.persona WHERE id_persona = @id_usuario_creador;

            INSERT INTO dbo.auditoria_accion (
                id_usuario, correo_usuario, modulo, accion, descripcion,
                tabla_afectada, pk_registro, fecha_hora, resultado
            ) VALUES (
                @id_usuario_creador, ISNULL(@correo_creador, N'sistema'),
                N'COTIZACIONES', N'CREAR', N'Cotización ' + @codigo_generado,
                N'cotizacion', CONVERT(NVARCHAR(20), @id_cotizacion),
                SYSDATETIME(), 'EXITO'
            );
        END TRY
        BEGIN CATCH
            PRINT N'[WARN] Auditoría no registrada: ' + ERROR_MESSAGE();
        END CATCH;

        COMMIT TRANSACTION;
        SELECT @id_cotizacion AS id_cotizacion, @codigo AS codigo,
               1 AS version_numero, 'BORRADOR' AS estado;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DECLARE @error NVARCHAR(4000) =
            N'sp_cotizacion_create_v6 ERROR [' + CONVERT(NVARCHAR(10), ERROR_NUMBER())
            + N'] línea ' + CONVERT(NVARCHAR(10), ERROR_LINE()) + N': ' + ERROR_MESSAGE();
        THROW 51099, @error, 1;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_list_paged
    @estado NVARCHAR(20) = NULL,
    @id_empresa INT = NULL,
    @id_tipo INT = NULL,
    @id_usuario_creador INT = NULL,
    @id_vendedor INT = NULL,
    @fecha_desde DATE = NULL,
    @fecha_hasta DATE = NULL,
    @search_term NVARCHAR(255) = NULL,
    @incluir_eliminados BIT = 0,
    @anio INT = NULL,
    @page INT = 1,
    @per_page INT = 50,
    @area_tipo_1 INT = NULL,
    @area_tipo_2 INT = NULL,
    @filtrar_areas BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF @page IS NULL OR @page < 1 SET @page = 1;
    IF @per_page IS NULL OR @per_page < 1 OR @per_page > 5000 SET @per_page = 50;

    DECLARE @offset INT = (@page - 1) * @per_page;
    SELECT c.id_cotizacion, c.codigo, c.version_numero, c.estado,
           CONVERT(VARCHAR(10), c.fecha_creacion, 23) AS fecha_creacion,
           c.fecha_envio, c.fecha_aprobacion, c.fecha_cancelacion, c.fecha_cierre,
           c.fecha_proximo_seguimiento, c.titulo_documento, c.total, c.moneda,
           c.id_empresa, c.id_tipo, c.id_vendedor, c.id_usuario_creador,
           e.razon_social AS empresa_razon_social,
           e.nombre_comercial AS empresa_nombre_comercial, e.ruc AS empresa_ruc,
           COALESCE(tc.codigo, 'COTIZACION') AS tipo_codigo,
           COALESCE(tc.nombre, N'Cotización') AS tipo_nombre,
           p.nombres + N' ' + p.apellido_paterno AS vendedor_nombre,
           pc.nombres + N' ' + pc.apellido_paterno AS creador_nombre,
           (SELECT COUNT(*) FROM dbo.cotizacion_comunicacion cc
            WHERE cc.id_cotizacion = c.id_cotizacion) AS total_comunicaciones
    FROM dbo.cotizacion c
    INNER JOIN dbo.empresa e ON c.id_empresa = e.id_empresa
    LEFT JOIN dbo.cotizacion_tipo_catalogo tc ON c.id_tipo = tc.id_tipo
    LEFT JOIN dbo.persona p ON c.id_vendedor = p.id_persona
    LEFT JOIN dbo.persona pc ON c.id_usuario_creador = pc.id_persona
    WHERE (@incluir_eliminados = 1 OR ISNULL(c.eliminado, 0) = 0)
      AND (@estado IS NULL OR c.estado = @estado)
      AND (@id_empresa IS NULL OR c.id_empresa = @id_empresa)
      AND (@id_tipo IS NULL OR c.id_tipo = @id_tipo)
      AND (@id_usuario_creador IS NULL OR c.id_usuario_creador = @id_usuario_creador)
      AND (@id_vendedor IS NULL OR c.id_vendedor = @id_vendedor)
      AND (@fecha_desde IS NULL OR CAST(c.fecha_creacion AS DATE) >= @fecha_desde)
      AND (@fecha_hasta IS NULL OR CAST(c.fecha_creacion AS DATE) <= @fecha_hasta)
      AND (@anio IS NULL OR YEAR(c.fecha_creacion) = @anio)
      AND (@filtrar_areas = 0 OR c.id_tipo = @area_tipo_1 OR c.id_tipo = @area_tipo_2
           OR (c.id_tipo IS NULL AND @area_tipo_2 IS NOT NULL AND @area_tipo_2 <> 0))
      AND (@search_term IS NULL OR c.codigo LIKE N'%' + @search_term + N'%'
           OR c.motivo LIKE N'%' + @search_term + N'%'
           OR c.titulo_documento LIKE N'%' + @search_term + N'%'
           OR e.razon_social LIKE N'%' + @search_term + N'%'
           OR e.nombre_comercial LIKE N'%' + @search_term + N'%'
           OR e.ruc LIKE N'%' + @search_term + N'%')
    ORDER BY c.id_cotizacion DESC
    OFFSET @offset ROWS FETCH NEXT @per_page ROWS ONLY;

    SELECT COUNT(*) AS total
    FROM dbo.cotizacion c
    INNER JOIN dbo.empresa e ON c.id_empresa = e.id_empresa
    WHERE (@incluir_eliminados = 1 OR ISNULL(c.eliminado, 0) = 0)
      AND (@estado IS NULL OR c.estado = @estado)
      AND (@id_empresa IS NULL OR c.id_empresa = @id_empresa)
      AND (@id_tipo IS NULL OR c.id_tipo = @id_tipo)
      AND (@id_usuario_creador IS NULL OR c.id_usuario_creador = @id_usuario_creador)
      AND (@id_vendedor IS NULL OR c.id_vendedor = @id_vendedor)
      AND (@fecha_desde IS NULL OR CAST(c.fecha_creacion AS DATE) >= @fecha_desde)
      AND (@fecha_hasta IS NULL OR CAST(c.fecha_creacion AS DATE) <= @fecha_hasta)
      AND (@anio IS NULL OR YEAR(c.fecha_creacion) = @anio)
      AND (@filtrar_areas = 0 OR c.id_tipo = @area_tipo_1 OR c.id_tipo = @area_tipo_2
           OR (c.id_tipo IS NULL AND @area_tipo_2 IS NOT NULL AND @area_tipo_2 <> 0))
      AND (@search_term IS NULL OR c.codigo LIKE N'%' + @search_term + N'%'
           OR c.motivo LIKE N'%' + @search_term + N'%'
           OR c.titulo_documento LIKE N'%' + @search_term + N'%'
           OR e.razon_social LIKE N'%' + @search_term + N'%'
           OR e.nombre_comercial LIKE N'%' + @search_term + N'%'
           OR e.ruc LIKE N'%' + @search_term + N'%');
END;
GO

IF OBJECT_ID(N'dbo.sp_cotizacion_update_legacy', N'P') IS NULL
   AND OBJECT_ID(N'dbo.sp_cotizacion_update', N'P') IS NOT NULL
BEGIN
    EXEC sp_rename N'dbo.sp_cotizacion_update', N'sp_cotizacion_update_legacy', N'OBJECT';
END;
GO

IF OBJECT_ID(N'dbo.sp_cotizacion_update_legacy', N'P') IS NOT NULL
BEGIN
    EXEC(N'
    CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_update
        @id_cotizacion INT,
        @id_usuario INT,
        @id_empresa_contacto INT = NULL,
        @id_sucursal INT = NULL,
        @id_tipo INT = NULL,
        @id_forma_pago INT = NULL,
        @id_garantia INT = NULL,
        @id_plazo_entrega INT = NULL,
        @id_validez INT = NULL,
        @id_cuenta_bancaria INT = NULL,
        @id_zona_pricing INT = NULL,
        @id_vendedor INT = NULL,
        @titulo_documento NVARCHAR(200) = NULL,
        @motivo NVARCHAR(500) = NULL,
        @observaciones NVARCHAR(MAX) = NULL,
        @moneda NVARCHAR(10) = NULL,
        @igv_pct DECIMAL(5,2) = NULL,
        @descuento_global_pct DECIMAL(5,2) = NULL,
        @detalle_json NVARCHAR(MAX) = NULL,
        @forzar_version BIT = 0
    AS
    BEGIN
        SET NOCOUNT ON;

        DECLARE @estado_actual NVARCHAR(30);
        SELECT @estado_actual = estado
        FROM dbo.cotizacion
        WHERE id_cotizacion = @id_cotizacion;

        IF @estado_actual IS NULL
            THROW 51120, N''Cotización no encontrada.'', 1;
        IF UPPER(@estado_actual) IN (N''APROBADA'', N''RECHAZADA'', N''CANCELADA'', N''ANULADA'', N''ANULADO'')
            THROW 51121, N''No se puede modificar una cotización aprobada, rechazada o anulada.'', 1;

        EXEC dbo.sp_cotizacion_update_legacy
            @id_cotizacion = @id_cotizacion,
            @id_usuario = @id_usuario,
            @id_empresa_contacto = @id_empresa_contacto,
            @id_sucursal = @id_sucursal,
            @id_tipo = @id_tipo,
            @id_forma_pago = @id_forma_pago,
            @id_garantia = @id_garantia,
            @id_plazo_entrega = @id_plazo_entrega,
            @id_validez = @id_validez,
            @id_cuenta_bancaria = @id_cuenta_bancaria,
            @id_zona_pricing = @id_zona_pricing,
            @id_vendedor = @id_vendedor,
            @titulo_documento = @titulo_documento,
            @motivo = @motivo,
            @observaciones = @observaciones,
            @moneda = @moneda,
            @igv_pct = @igv_pct,
            @descuento_global_pct = @descuento_global_pct,
            @detalle_json = @detalle_json,
            @forzar_version = @forzar_version;
    END;');
END;
GO

PRINT N'Migración 18 aplicada: correlativos por empresa/año/área y permisos de cotizaciones por usuario.';
GO
