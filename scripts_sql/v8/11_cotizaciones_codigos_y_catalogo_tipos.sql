/* Cotizaciones: códigos sin EMP y catálogo administrable de tipos de producto */
USE [MonosyncERP];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF OBJECT_ID(N'dbo.cotizacion_producto_tipo_catalogo', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.cotizacion_producto_tipo_catalogo (
        codigo NVARCHAR(60) NOT NULL,
        nombre NVARCHAR(120) NOT NULL,
        orden INT NOT NULL CONSTRAINT DF_cotizacion_producto_tipo_orden DEFAULT (0),
        activo BIT NOT NULL CONSTRAINT DF_cotizacion_producto_tipo_activo DEFAULT (1),
        fecha_creacion DATETIME2(0) NOT NULL CONSTRAINT DF_cotizacion_producto_tipo_creacion DEFAULT (SYSDATETIME()),
        fecha_modificacion DATETIME2(0) NULL,
        id_usuario_creacion INT NULL,
        id_usuario_modificacion INT NULL,
        CONSTRAINT PK_cotizacion_producto_tipo_catalogo PRIMARY KEY CLUSTERED (codigo)
    );
END
GO

INSERT INTO dbo.cotizacion_producto_tipo_catalogo (codigo, nombre, orden, activo)
SELECT tipos.codigo,
       CASE tipos.codigo
           WHEN N'SOFTWARE' THEN N'Software'
           WHEN N'HARDWARE' THEN N'Hardware'
           WHEN N'FACIAL' THEN N'Facial'
           WHEN N'SERVICIO_SOFTWARE' THEN N'Servicio de Software'
           WHEN N'SERVICIO_HARDWARE' THEN N'Servicio de Hardware'
           WHEN N'INSTALACION' THEN N'Instalación'
           WHEN N'ACCESORIO' THEN N'Accesorio'
           WHEN N'REPUESTO' THEN N'Repuesto'
           WHEN N'FOTOCHECK' THEN N'Fotocheck'
           WHEN N'DESARROLLO' THEN N'Desarrollo'
           ELSE tipos.codigo
       END,
       ROW_NUMBER() OVER (ORDER BY tipos.codigo),
       1
FROM (
    SELECT DISTINCT LTRIM(RTRIM(id_tipo_producto)) AS codigo
    FROM dbo.cotizacion_producto_catalogo
    WHERE NULLIF(LTRIM(RTRIM(id_tipo_producto)), N'') IS NOT NULL
) AS tipos
WHERE NOT EXISTS (
    SELECT 1
    FROM dbo.cotizacion_producto_tipo_catalogo actual
    WHERE actual.codigo = tipos.codigo
);
GO

IF NOT EXISTS (SELECT 1 FROM dbo.cotizacion_producto_tipo_catalogo WHERE codigo = N'INSTALACION_ACCESORIOS')
    INSERT INTO dbo.cotizacion_producto_tipo_catalogo (codigo, nombre, orden, activo)
    VALUES (N'INSTALACION_ACCESORIOS', N'Instalación de accesorios', 100, 1);
IF NOT EXISTS (SELECT 1 FROM dbo.cotizacion_producto_tipo_catalogo WHERE codigo = N'SERVICIO')
    INSERT INTO dbo.cotizacion_producto_tipo_catalogo (codigo, nombre, orden, activo)
    VALUES (N'SERVICIO', N'Servicios', 101, 1);
GO

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @codigos TABLE (
        id_cotizacion INT NOT NULL PRIMARY KEY,
        codigo_nuevo NVARCHAR(40) NOT NULL
    );

    INSERT INTO @codigos (id_cotizacion, codigo_nuevo)
    SELECT id_cotizacion, REPLACE(codigo, N'-EMP', N'-')
    FROM dbo.cotizacion
    WHERE codigo LIKE N'%-EMP%';

    IF EXISTS (
        SELECT codigo_nuevo
        FROM (
            SELECT codigo_nuevo FROM @codigos
            UNION ALL
            SELECT codigo FROM dbo.cotizacion
            WHERE codigo NOT LIKE N'%-EMP%'
        ) codigos_finales
        GROUP BY codigo_nuevo
        HAVING COUNT(*) > 1
    )
        THROW 51100, N'No se actualizaron los códigos: quitar EMP produciría códigos duplicados.', 1;

    IF EXISTS (
        SELECT 1
        FROM dbo.cotizacion c
        INNER JOIN @codigos m
            ON c.codigo = N'__MIG__' + CONVERT(NVARCHAR(20), m.id_cotizacion)
        WHERE c.id_cotizacion <> m.id_cotizacion
    )
        THROW 51101, N'No se actualizaron los códigos: el código temporal de migración ya existe.', 1;

    UPDATE c
    SET codigo = N'__MIG__' + CONVERT(NVARCHAR(20), c.id_cotizacion)
    FROM dbo.cotizacion c
    INNER JOIN @codigos m ON m.id_cotizacion = c.id_cotizacion;

    UPDATE c
    SET codigo = m.codigo_nuevo
    FROM dbo.cotizacion c
    INNER JOIN @codigos m ON m.id_cotizacion = c.id_cotizacion;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

CREATE OR ALTER PROCEDURE dbo.sp_cotizacion_preview_codigo
    @id_empresa INT,
    @id_tipo INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.empresa WHERE id_empresa = @id_empresa)
    BEGIN
        SELECT NULL AS codigo_proximo, NULL AS codigo_empresa,
               N'La empresa seleccionada no existe.' AS advertencia;
        RETURN;
    END

    DECLARE @prefijo NVARCHAR(20);
    SELECT @prefijo = prefijo_codigo
    FROM dbo.cotizacion_tipo_catalogo
    WHERE id_tipo = @id_tipo AND activo = 1;

    IF @prefijo IS NULL OR LTRIM(RTRIM(@prefijo)) = N''
    BEGIN
        SELECT NULL AS codigo_proximo, NULL AS codigo_empresa,
               N'El tipo de cotización no está activo o no tiene prefijo.' AS advertencia;
        RETURN;
    END

    DECLARE @anio INT = YEAR(SYSDATETIME());
    DECLARE @ultimo INT = 0;
    SELECT @ultimo = ISNULL(ultimo_correlativo, 0)
    FROM dbo.cotizacion_correlativo_anual
    WHERE id_empresa = @id_empresa
      AND id_tipo = @id_tipo
      AND anio = @anio;

    DECLARE @proximo INT = ISNULL(@ultimo, 0) + 1;

    SELECT @prefijo + N'-' + RIGHT(N'000000' + CAST(@id_empresa AS NVARCHAR(10)), 6)
               + N'-' + CAST(@anio AS NVARCHAR(4))
               + N'-' + RIGHT(N'0000' + CAST(@proximo AS NVARCHAR(10)), 4) AS codigo_proximo,
           @prefijo AS codigo_empresa,
           @anio AS anio,
           @proximo AS proximo_correlativo,
           NULL AS advertencia;
END;
GO

PRINT N'[OK] Catálogo de tipos de producto/servicio y vista previa sin EMP listos.';
