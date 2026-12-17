/*
 * Migration 14: restore the canonical quote update procedure.
 * The detail is keyed by its input order, so repeated catalog product IDs
 * remain separate valid lines instead of colliding in a product-ID set.
 */
USE [MonosyncERP];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_update
    @id_cotizacion           INT,
    @id_usuario              INT,
    @id_empresa_contacto     INT = NULL,
    @id_sucursal             INT = NULL,
    @id_tipo                 INT = NULL,
    @id_forma_pago           INT = NULL,
    @id_garantia             INT = NULL,
    @id_plazo_entrega        INT = NULL,
    @id_validez              INT = NULL,
    @id_cuenta_bancaria      INT = NULL,
    @id_zona_pricing         INT = NULL,
    @id_vendedor             INT = NULL,
    @titulo_documento        NVARCHAR(200) = NULL,
    @motivo                  NVARCHAR(500) = NULL,
    @observaciones           NVARCHAR(MAX) = NULL,
    @moneda                  NVARCHAR(10) = NULL,
    @igv_pct                 DECIMAL(5,2) = NULL,
    @descuento_global_pct    DECIMAL(5,2) = NULL,
    @detalle_json            NVARCHAR(MAX) = NULL,
    @forzar_version          BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @estado_actual NVARCHAR(20);
        SELECT @estado_actual = estado
        FROM dbo.cotizacion
        WHERE id_cotizacion = @id_cotizacion;

        IF @estado_actual IS NULL
            THROW 51040, N'Cotización no encontrada.', 1;

        IF @estado_actual NOT IN ('BORRADOR','PENDIENTE_ENVIO') AND @forzar_version = 0
            THROW 51041,
                N'La cotización no puede editarse directamente en su estado actual. Use versionado.',
                1;

        IF @estado_actual NOT IN ('BORRADOR','PENDIENTE_ENVIO') AND @forzar_version = 1
        BEGIN
            DECLARE @v_actual INT;
            SELECT @v_actual = version_numero
            FROM dbo.cotizacion
            WHERE id_cotizacion = @id_cotizacion;

            DECLARE @snapshot NVARCHAR(MAX);
            DECLARE @codigo_actual NVARCHAR(40);
            SELECT @codigo_actual = codigo
            FROM dbo.cotizacion
            WHERE id_cotizacion = @id_cotizacion;

            SET @snapshot = (
                SELECT
                    (SELECT * FROM dbo.cotizacion
                     WHERE id_cotizacion = @id_cotizacion
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS cabecera,
                    (SELECT * FROM dbo.cotizacion_detalle
                     WHERE id_cotizacion = @id_cotizacion
                     FOR JSON PATH) AS detalle
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );

            INSERT INTO dbo.cotizacion_version
                (id_cotizacion, version_numero, codigo_versionado, id_usuario, motivo, snapshot_json, fecha_version)
            VALUES
                (@id_cotizacion, @v_actual, @codigo_actual + N'.' + CAST(@v_actual AS NVARCHAR(5)),
                 @id_usuario, N'Versión antes de edición', @snapshot, SYSDATETIME());

            UPDATE dbo.cotizacion
            SET version_numero = @v_actual + 1
            WHERE id_cotizacion = @id_cotizacion;
        END

        DECLARE @snap_forma_pago NVARCHAR(500) = NULL;
        DECLARE @snap_garantia NVARCHAR(500) = NULL;
        DECLARE @snap_plazo NVARCHAR(500) = NULL;
        DECLARE @snap_validez NVARCHAR(500) = NULL;
        DECLARE @snap_cuenta NVARCHAR(MAX) = NULL;

        IF @id_forma_pago IS NOT NULL
            SELECT @snap_forma_pago = descripcion
            FROM dbo.cotizacion_forma_pago
            WHERE id_forma_pago = @id_forma_pago;
        IF @id_garantia IS NOT NULL
            SELECT @snap_garantia = descripcion
            FROM dbo.cotizacion_garantia
            WHERE id_garantia = @id_garantia;
        IF @id_plazo_entrega IS NOT NULL
            SELECT @snap_plazo = descripcion
            FROM dbo.cotizacion_plazo_entrega
            WHERE id_plazo = @id_plazo_entrega;
        IF @id_validez IS NOT NULL
            SELECT @snap_validez = descripcion
            FROM dbo.cotizacion_validez
            WHERE id_validez = @id_validez;
        IF @id_cuenta_bancaria IS NOT NULL
            SELECT @snap_cuenta = banco + N' - Cuenta: ' + numero_cuenta
                                 + CASE WHEN cci IS NOT NULL THEN N' - CCI: ' + cci ELSE N'' END
            FROM dbo.cotizacion_cuenta_bancaria
            WHERE id_cuenta = @id_cuenta_bancaria;

        UPDATE dbo.cotizacion
        SET
            id_empresa_contacto = ISNULL(@id_empresa_contacto, id_empresa_contacto),
            id_sucursal = @id_sucursal,
            id_tipo = ISNULL(@id_tipo, id_tipo),
            id_forma_pago = @id_forma_pago,
            id_garantia = @id_garantia,
            id_plazo_entrega = @id_plazo_entrega,
            id_validez = @id_validez,
            id_cuenta_bancaria = @id_cuenta_bancaria,
            id_zona_pricing = @id_zona_pricing,
            id_vendedor = @id_vendedor,
            titulo_documento = ISNULL(@titulo_documento, titulo_documento),
            motivo = @motivo,
            observaciones = @observaciones,
            moneda = ISNULL(@moneda, moneda),
            igv_pct = ISNULL(@igv_pct, igv_pct),
            descuento_global_pct = ISNULL(@descuento_global_pct, descuento_global_pct),
            snapshot_forma_pago = ISNULL(@snap_forma_pago, snapshot_forma_pago),
            snapshot_garantia = ISNULL(@snap_garantia, snapshot_garantia),
            snapshot_plazo_entrega = ISNULL(@snap_plazo, snapshot_plazo_entrega),
            snapshot_validez = ISNULL(@snap_validez, snapshot_validez),
            snapshot_cuenta_bancaria = ISNULL(@snap_cuenta, snapshot_cuenta_bancaria),
            id_usuario_actualizo = @id_usuario,
            fecha_actualizacion = SYSDATETIME()
        WHERE id_cotizacion = @id_cotizacion;

        IF @detalle_json IS NOT NULL AND LEN(@detalle_json) > 2
        BEGIN
            DELETE FROM dbo.cotizacion_detalle
            WHERE id_cotizacion = @id_cotizacion;

            INSERT INTO dbo.cotizacion_detalle (
                id_cotizacion, orden, id_producto_catalogo, codigo, descripcion,
                cantidad, unidad_medida, precio_unitario, descuento_pct,
                descuento_monto, subtotal, afecto_igv, id_zona_pricing
            )
            SELECT
                @id_cotizacion,
                ROW_NUMBER() OVER (ORDER BY TRY_CONVERT(INT, d.[key])),
                TRY_CAST(JSON_VALUE(d.[value], '$.id_producto_catalogo') AS INT),
                JSON_VALUE(d.[value], '$.codigo'),
                JSON_VALUE(d.[value], '$.descripcion'),
                ISNULL(TRY_CAST(JSON_VALUE(d.[value], '$.cantidad') AS DECIMAL(10,2)), 1),
                ISNULL(JSON_VALUE(d.[value], '$.unidad_medida'), 'UND'),
                ISNULL(TRY_CAST(JSON_VALUE(d.[value], '$.precio_unitario') AS DECIMAL(12,2)), 0),
                ISNULL(TRY_CAST(JSON_VALUE(d.[value], '$.descuento_pct') AS DECIMAL(5,2)), 0),
                0, 0,
                ISNULL(TRY_CAST(JSON_VALUE(d.[value], '$.afecto_igv') AS BIT), 1),
                TRY_CAST(JSON_VALUE(d.[value], '$.id_zona_pricing') AS INT)
            FROM OPENJSON(@detalle_json) AS d;

            UPDATE dbo.cotizacion_detalle
            SET descuento_monto = ROUND(cantidad * precio_unitario * descuento_pct / 100.0, 2),
                subtotal = ROUND(cantidad * precio_unitario * (1 - descuento_pct/100.0), 2)
            WHERE id_cotizacion = @id_cotizacion;

            EXEC dbo.sp_cotizacion_calcular_totales
                @id_cotizacion = @id_cotizacion;
        END

        COMMIT TRANSACTION;

        SELECT 1 AS success, @id_cotizacion AS id_cotizacion;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
