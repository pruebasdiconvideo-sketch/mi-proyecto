USE [MonosyncERP];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @constraint_name SYSNAME;
    DECLARE @sql NVARCHAR(MAX);

    IF OBJECT_ID(N'dbo.ticket_documento', N'U') IS NULL
       OR COL_LENGTH(N'dbo.ticket_documento', N'fecha_registro') IS NULL
    BEGIN
        THROW 50001, 'No existe dbo.ticket_documento.fecha_registro.', 1;
    END;

    SELECT @constraint_name = dc.name
    FROM sys.default_constraints AS dc
    WHERE dc.parent_object_id = OBJECT_ID(N'dbo.ticket_documento')
      AND dc.parent_column_id = COLUMNPROPERTY(
          OBJECT_ID(N'dbo.ticket_documento'), N'fecha_registro', 'ColumnId'
      );

    IF @constraint_name IS NOT NULL
    BEGIN
        SET @sql = N'ALTER TABLE dbo.ticket_documento DROP CONSTRAINT '
            + QUOTENAME(@constraint_name) + N';';
        EXEC sys.sp_executesql @sql;
    END;

    ALTER TABLE dbo.ticket_documento
        ADD CONSTRAINT DF_ticket_documento_fecha
        DEFAULT (SYSDATETIME()) FOR fecha_registro;

    IF OBJECT_ID(N'dbo.ticket_eliminacion_historial', N'U') IS NULL
       OR COL_LENGTH(N'dbo.ticket_eliminacion_historial', N'fecha_eliminacion') IS NULL
    BEGIN
        THROW 50002, 'No existe dbo.ticket_eliminacion_historial.fecha_eliminacion.', 1;
    END;

    SET @constraint_name = NULL;
    SELECT @constraint_name = dc.name
    FROM sys.default_constraints AS dc
    WHERE dc.parent_object_id = OBJECT_ID(N'dbo.ticket_eliminacion_historial')
      AND dc.parent_column_id = COLUMNPROPERTY(
          OBJECT_ID(N'dbo.ticket_eliminacion_historial'), N'fecha_eliminacion', 'ColumnId'
      );

    IF @constraint_name IS NOT NULL
    BEGIN
        SET @sql = N'ALTER TABLE dbo.ticket_eliminacion_historial DROP CONSTRAINT '
            + QUOTENAME(@constraint_name) + N';';
        EXEC sys.sp_executesql @sql;
    END;

    ALTER TABLE dbo.ticket_eliminacion_historial
        ADD CONSTRAINT DF_ticket_eliminacion_historial_fecha
        DEFAULT (SYSDATETIME()) FOR fecha_eliminacion;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
