/*
 * Migration 16: deduplicate affected quote IDs before recalculating totals.
 * The trigger fires once per statement, and inserted/deleted may contain
 * several detail rows for the same quote.
 */
USE [MonosyncERP];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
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
            EXEC dbo.sp_cotizacion_calcular_totales @id_cotizacion = @id;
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
