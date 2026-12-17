/*
 * Migration 17: restore the quote area selector and issue area/year sequences.
 * Run after migration 13 (and 16 if the detail trigger fix is required).
 */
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

IF OBJECT_ID(N'dbo.cotizacion_correlativo_area', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.cotizacion_correlativo_area (
        id_tipo INT NOT NULL,
        anio INT NOT NULL,
        ultimo_correlativo INT NOT NULL,
        fecha_actualizacion DATETIME2(0) NOT NULL
            CONSTRAINT DF_cotizacion_correlativo_area_fecha DEFAULT SYSDATETIME(),
        CONSTRAINT PK_cotizacion_correlativo_area PRIMARY KEY (id_tipo, anio),
        CONSTRAINT FK_cotizacion_correlativo_area_tipo
            FOREIGN KEY (id_tipo) REFERENCES dbo.cotizacion_tipo_catalogo(id_tipo)
    );
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_calcular_totales
    @id_cotizacion INT,
    @retornar_resultado BIT = 1
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @subtotal_afecto DECIMAL(14,2) = 0;
    DECLARE @subtotal_no_afecto DECIMAL(14,2) = 0;
    DECLARE @desc_pct DECIMAL(5,2);
    DECLARE @desc_monto DECIMAL(14,2);
    DECLARE @base DECIMAL(14,2);
    DECLARE @igv_pct DECIMAL(5,2);
    DECLARE @igv_monto DECIMAL(14,2);
    DECLARE @total DECIMAL(14,2);

    SELECT @desc_pct = ISNULL(descuento_global_pct, 0),
           @igv_pct = ISNULL(igv_pct, 18.00)
    FROM dbo.cotizacion
    WHERE id_cotizacion = @id_cotizacion;

    SELECT
        @subtotal_afecto = SUM(CASE WHEN afecto_igv = 1
            THEN cantidad * precio_unitario * (1 - descuento_pct / 100.0) ELSE 0 END),
        @subtotal_no_afecto = SUM(CASE WHEN afecto_igv = 0
            THEN cantidad * precio_unitario * (1 - descuento_pct / 100.0) ELSE 0 END)
    FROM dbo.cotizacion_detalle
    WHERE id_cotizacion = @id_cotizacion;

    SET @subtotal_afecto = ISNULL(@subtotal_afecto, 0);
    SET @subtotal_no_afecto = ISNULL(@subtotal_no_afecto, 0);
    SET @desc_monto = ROUND((@subtotal_afecto + @subtotal_no_afecto) * @desc_pct / 100.0, 2);

    DECLARE @desc_ratio DECIMAL(10,6) =
        CASE WHEN @subtotal_afecto + @subtotal_no_afecto > 0
             THEN @desc_monto / (@subtotal_afecto + @subtotal_no_afecto)
             ELSE 0 END;

    SET @base = ROUND((@subtotal_afecto + @subtotal_no_afecto) * (1 - @desc_ratio), 2);
    SET @igv_monto = ROUND(@subtotal_afecto * (1 - @desc_ratio) * @igv_pct / 100.0, 2);
    SET @total = @base + @igv_monto;

    UPDATE dbo.cotizacion
    SET subtotal = @subtotal_afecto + @subtotal_no_afecto,
        descuento_global_monto = @desc_monto,
        base_imponible = @base,
        igv_monto = @igv_monto,
        total = @total
    WHERE id_cotizacion = @id_cotizacion;

    IF @retornar_resultado = 1
        SELECT @subtotal_afecto + @subtotal_no_afecto AS subtotal,
               @desc_monto AS descuento_global_monto,
               @base AS base_imponible,
               @igv_monto AS igv_monto,
               @total AS total;
END;
GO

CREATE OR ALTER TRIGGER dbo.tr_cotizacion_detalle_recalc
ON dbo.cotizacion_detalle
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @ids TABLE (id_cotizacion INT PRIMARY KEY);

    INSERT INTO @ids (id_cotizacion)
    SELECT id_cotizacion FROM inserted
    UNION
    SELECT id_cotizacion FROM deleted;

    DECLARE @id INT;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT id_cotizacion FROM @ids;

    OPEN c;
    FETCH NEXT FROM c INTO @id;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            EXEC dbo.sp_cotizacion_calcular_totales
                @id_cotizacion = @id,
                @retornar_resultado = 0;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() = -1
                THROW;

            PRINT N'[WARN] tr_cotizacion_detalle_recalc: no se pudo recalcular cotización #'
                + CAST(@id AS NVARCHAR(10));
        END CATCH;

        FETCH NEXT FROM c INTO @id;
    END

    CLOSE c;
    DEALLOCATE c;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_preview_codigo_v2
    @id_tipo INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @anio INT = YEAR(SYSDATETIME());
    DECLARE @prefijo NVARCHAR(20);
    DECLARE @ultimo INT;
    DECLARE @anioTexto NVARCHAR(4) = CONVERT(NVARCHAR(4), @anio);

    SELECT @prefijo = prefijo_codigo
    FROM dbo.cotizacion_tipo_catalogo
    WHERE id_tipo = @id_tipo
      AND activo = 1
      AND codigo IN (N'VENTAS', N'SOPORTE');

    IF @prefijo IS NULL
        THROW 51101, N'El área indicada no está disponible para cotizaciones.', 1;

    SELECT @ultimo = ultimo_correlativo
    FROM dbo.cotizacion_correlativo_area
    WHERE id_tipo = @id_tipo AND anio = @anio;

    IF @ultimo IS NULL
    BEGIN
        SELECT @ultimo = COALESCE(MAX(TRY_CONVERT(INT, PARSENAME(REPLACE(c.codigo, N'-', N'.'), 1))), 0)
        FROM dbo.cotizacion c
        WHERE c.fecha_creacion >= DATEFROMPARTS(@anio, 1, 1)
          AND c.fecha_creacion < DATEFROMPARTS(@anio + 1, 1, 1)
          AND c.codigo LIKE @prefijo + N'-%'
          AND c.codigo LIKE N'%-' + @anioTexto + N'-%';
    END;

    SET @ultimo = ISNULL(@ultimo, 0) + 1;

    SELECT @prefijo + N'-' + @anioTexto + N'-'
           + CASE WHEN @ultimo < 10000
                  THEN RIGHT(N'0000' + CONVERT(NVARCHAR(10), @ultimo), 4)
                  ELSE CONVERT(NVARCHAR(10), @ultimo) END AS codigo_proximo,
           @anio AS anio,
           @ultimo AS proximo_correlativo;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_create_v5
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
           AND NOT EXISTS (SELECT 1 FROM dbo.empresa_contacto WHERE id_empresa_contacto = @id_empresa_contacto)
            THROW 51005, N'El contacto indicado no existe.', 1;
        IF @id_sucursal IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.empresa_sucursal
                           WHERE id_sucursal = @id_sucursal AND id_empresa = @id_empresa)
            THROW 51006, N'La sucursal indicada no pertenece a la empresa.', 1;
        IF @id_vendedor IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.persona WHERE id_persona = @id_vendedor)
            THROW 51007, N'El vendedor indicado no existe.', 1;

        DECLARE @prefijo NVARCHAR(20);
        DECLARE @titulo_tipo NVARCHAR(200);
        SELECT @prefijo = prefijo_codigo,
               @titulo_tipo = titulo_documento
        FROM dbo.cotizacion_tipo_catalogo
        WHERE id_tipo = @id_tipo
          AND activo = 1
          AND codigo IN (N'VENTAS', N'SOPORTE');

        IF @prefijo IS NULL
            THROW 51101, N'El área indicada no está disponible para cotizaciones.', 1;

        DECLARE @anio INT = YEAR(SYSDATETIME());
        DECLARE @anioTexto NVARCHAR(4) = CONVERT(NVARCHAR(4), @anio);
        DECLARE @ultimo INT;
        DECLARE @correlativo INT;
        DECLARE @codigo_generado NVARCHAR(40);

        SELECT @ultimo = ultimo_correlativo
        FROM dbo.cotizacion_correlativo_area WITH (UPDLOCK, HOLDLOCK)
        WHERE id_tipo = @id_tipo AND anio = @anio;

        IF @ultimo IS NULL
        BEGIN
            SELECT @ultimo = COALESCE(MAX(TRY_CONVERT(INT, PARSENAME(REPLACE(c.codigo, N'-', N'.'), 1))), 0)
            FROM dbo.cotizacion c
            WHERE c.fecha_creacion >= DATEFROMPARTS(@anio, 1, 1)
              AND c.fecha_creacion < DATEFROMPARTS(@anio + 1, 1, 1)
              AND c.codigo LIKE @prefijo + N'-%'
              AND c.codigo LIKE N'%-' + @anioTexto + N'-%';

            SET @correlativo = ISNULL(@ultimo, 0) + 1;
            INSERT INTO dbo.cotizacion_correlativo_area
                (id_tipo, anio, ultimo_correlativo, fecha_actualizacion)
            VALUES
                (@id_tipo, @anio, @correlativo, SYSDATETIME());
        END
        ELSE
        BEGIN
            SET @correlativo = @ultimo + 1;
            UPDATE dbo.cotizacion_correlativo_area
            SET ultimo_correlativo = @correlativo,
                fecha_actualizacion = SYSDATETIME()
            WHERE id_tipo = @id_tipo AND anio = @anio;
        END;

        SET @codigo_generado = @prefijo + N'-' + @anioTexto + N'-'
            + CASE WHEN @correlativo < 10000
                   THEN RIGHT(N'0000' + CONVERT(NVARCHAR(10), @correlativo), 4)
                   ELSE CONVERT(NVARCHAR(10), @correlativo) END;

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
            N'sp_cotizacion_create_v5 ERROR [' + CONVERT(NVARCHAR(10), ERROR_NUMBER())
            + N'] línea ' + CONVERT(NVARCHAR(10), ERROR_LINE()) + N': ' + ERROR_MESSAGE();
        THROW 51099, @error, 1;
    END CATCH;
END;
GO

PRINT N'Migración 17 aplicada: Ventas (VENT) y Soporte (SERV), secuencia global por área y año.';
GO
