/*
 * Read-only diagnostic for duplicate-key errors in dbo.@ids while editing quotes.
 * Run this in the same database used by the application and share the results.
 */
USE [MonosyncERP];
GO
SET NOCOUNT ON;
GO

SELECT
    DB_NAME() AS base_actual,
    @@SERVERNAME AS servidor,
    o.modify_date AS fecha_modificacion_sp
FROM sys.objects AS o
WHERE o.object_id = OBJECT_ID(N'dbo.sp_cotizacion_update')
  AND o.type = 'P';
GO

SELECT
    OBJECT_SCHEMA_NAME(o.object_id) AS esquema,
    o.name AS objeto,
    o.type_desc AS tipo,
    o.modify_date AS fecha_modificacion,
    CASE WHEN p.posicion_ids > 0 THEN
        SUBSTRING(
            m.definition,
            CASE WHEN p.posicion_ids > 160 THEN p.posicion_ids - 160 ELSE 1 END,
            400
        )
    END AS fragmento_con_ids
FROM sys.sql_modules AS m
JOIN sys.objects AS o ON o.object_id = m.object_id
CROSS APPLY (
    SELECT NULLIF(CHARINDEX(N'@ids', LOWER(m.definition)), 0) AS posicion_ids
) AS p
WHERE o.object_id = OBJECT_ID(N'dbo.sp_cotizacion_update')
   OR p.posicion_ids > 0
ORDER BY
    CASE WHEN o.object_id = OBJECT_ID(N'dbo.sp_cotizacion_update') THEN 0 ELSE 1 END,
    o.type_desc,
    o.name;
GO

SELECT
    tr.name AS trigger_name,
    OBJECT_NAME(tr.parent_id) AS tabla,
    tr.is_disabled AS deshabilitado,
    tr.modify_date AS fecha_modificacion
FROM sys.triggers AS tr
WHERE tr.parent_id IN (
    OBJECT_ID(N'dbo.cotizacion'),
    OBJECT_ID(N'dbo.cotizacion_detalle')
)
ORDER BY tr.name;
GO
