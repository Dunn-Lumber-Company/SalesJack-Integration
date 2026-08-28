USE [BTTest];
GO

SET NOCOUNT ON;

/*
    Read-only verification for the fields SalesJack reported as missing.
    Run this in BTTest before changing the export contract.

    Decision rule:
      - Add an exact source column when it exists.
      - Review candidate aliases before mapping them.
      - Do not fabricate unavailable values or emit constant defaults.
*/

DECLARE @RequestedColumns TABLE
(
    TableName sysname NOT NULL,
    ColumnName sysname NOT NULL,
    PRIMARY KEY (TableName, ColumnName)
);

INSERT INTO @RequestedColumns (TableName, ColumnName)
VALUES
    (N'Customer',  N'Group2'),
    (N'Customer',  N'Group3'),
    (N'Customer',  N'LanguageID'),
    (N'Customer',  N'CreatedByID'),
    (N'Customer',  N'FirstPurchaseDate'),
    (N'Job',       N'JobID'),
    (N'Job',       N'Deleted'),
    (N'Job',       N'JobReference'),
    (N'OrderLine', N'RequiresStock'),
    (N'Region',    N'Deleted'),
    (N'Users',     N'LanguageID');

/* Result 1: exact source-column availability and data type. */
SELECT
    requested.TableName,
    requested.ColumnName,
    CASE WHEN sourceColumn.column_id IS NULL THEN 0 ELSE 1 END AS ExactColumnExists,
    TYPE_NAME(sourceColumn.user_type_id) AS DataType,
    sourceColumn.max_length AS MaxLength,
    sourceColumn.precision AS [Precision],
    sourceColumn.scale AS Scale,
    sourceColumn.is_nullable AS IsNullable
FROM @RequestedColumns AS requested
LEFT JOIN sys.tables AS sourceTable
    ON sourceTable.name = requested.TableName
   AND SCHEMA_NAME(sourceTable.schema_id) = N'dbo'
LEFT JOIN sys.columns AS sourceColumn
    ON sourceColumn.object_id = sourceTable.object_id
   AND sourceColumn.name = requested.ColumnName
ORDER BY
    requested.TableName,
    requested.ColumnName;

/* Result 2: possible aliases for fields that do not exist exactly. */
SELECT
    requested.TableName,
    requested.ColumnName AS RequestedColumn,
    candidate.name AS CandidateColumn,
    TYPE_NAME(candidate.user_type_id) AS DataType,
    candidate.is_nullable AS IsNullable
FROM @RequestedColumns AS requested
INNER JOIN sys.tables AS sourceTable
    ON sourceTable.name = requested.TableName
   AND SCHEMA_NAME(sourceTable.schema_id) = N'dbo'
INNER JOIN sys.columns AS candidate
    ON candidate.object_id = sourceTable.object_id
WHERE NOT EXISTS
(
    SELECT 1
    FROM sys.columns AS exactColumn
    WHERE exactColumn.object_id = sourceTable.object_id
      AND exactColumn.name = requested.ColumnName
)
AND
(
       (requested.ColumnName LIKE N'%Group%'    AND candidate.name LIKE N'%Group%')
    OR (requested.ColumnName LIKE N'%Language%' AND candidate.name LIKE N'%Language%')
    OR (requested.ColumnName LIKE N'%Created%'  AND candidate.name LIKE N'%Creat%')
    OR (requested.ColumnName LIKE N'%Purchase%' AND candidate.name LIKE N'%Purchas%')
    OR (requested.ColumnName LIKE N'%Stock%'    AND candidate.name LIKE N'%Stock%')
    OR (requested.ColumnName = N'Deleted'       AND
        (candidate.name LIKE N'%Delete%' OR candidate.name LIKE N'%Active%'))
)
ORDER BY
    requested.TableName,
    requested.ColumnName,
    candidate.column_id;

/* Result 3: confirm the three Job fields already exported by the current contract. */
SELECT TOP (25)
    JobID,
    Deleted,
    JobReference
FROM dbo.Job
ORDER BY JobID;
GO
