USE [btprod];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

/*
    SET NOEXEC remains active across GO batches. If either environment check
    fails, every later batch in this file is compiled but not executed.
*/
IF UPPER(CONVERT(sysname, SERVERPROPERTY('ServerName'))) <> N'AZ-SQLW22-01'
   OR DB_NAME() <> N'btprod'
BEGIN
    RAISERROR('This script may run only on AZ-SQLW22-01 / btprod.', 16, 1);
    SET NOEXEC ON;
END;
GO

/*
    File:        011_Verify_1782SalesJack_Production.sql
    Purpose:     Read-only verification of the production SalesJack SQL modules.
    Environment: Production btprod.
*/

DECLARE @ExpectedObjects TABLE
(
    ObjectName sysname NOT NULL,
    ObjectType char(2) NOT NULL
);

INSERT INTO @ExpectedObjects (ObjectName, ObjectType)
VALUES
    (N'dbo.1782SalesJackCsvText', N'FN'),
    (N'dbo.1782SalesJackWriteCsv', N'P'),
    (N'dbo.1782SalesJackDataExport', N'P');

IF EXISTS
(
    SELECT 1
    FROM @ExpectedObjects AS expected
    WHERE OBJECT_ID(expected.ObjectName, expected.ObjectType) IS NULL
)
BEGIN
    THROW 51000, 'One or more required 1782 SalesJack production objects are missing.', 1;
END;

DECLARE
    @InvalidObject sysname,
    @InvalidReason nvarchar(100),
    @InvalidMessage nvarchar(2048);

SELECT TOP (1)
    @InvalidObject = expected.ObjectName,
    @InvalidReason =
        CASE
            WHEN module.definition LIKE N'%[[]BTTest[]]%'
              OR module.definition LIKE N'%BTTest.%'
                THEN N'BTTest database reference'
            ELSE N'test object reference'
        END
FROM @ExpectedObjects AS expected
INNER JOIN sys.sql_modules AS module
    ON module.object_id = OBJECT_ID(expected.ObjectName)
WHERE module.definition LIKE N'%[[]BTTest[]]%'
   OR module.definition LIKE N'%BTTest.%'
   OR module.definition LIKE N'%SalesJackDataExport[_]Test%'
   OR module.definition LIKE N'%SalesJackCsvText[_]Test%'
   OR module.definition LIKE N'%SalesJackWriteCsv[_]Test%'
ORDER BY expected.ObjectName;

IF @InvalidObject IS NOT NULL
BEGIN
    SET @InvalidMessage =
        CONCAT
        (
            N'Production module ',
            @InvalidObject,
            N' contains a ',
            @InvalidReason,
            N'.'
        );

    THROW 51001, @InvalidMessage, 1;
END;

SELECT
    @@SERVERNAME AS CurrentServer,
    DB_NAME() AS CurrentDatabase,
    schemaInfo.name AS SchemaName,
    objectInfo.name AS ObjectName,
    objectInfo.type_desc AS ObjectType,
    objectInfo.create_date AS CreateDate,
    objectInfo.modify_date AS ModifyDate
FROM @ExpectedObjects AS expected
INNER JOIN sys.objects AS objectInfo
    ON objectInfo.object_id = OBJECT_ID(expected.ObjectName)
INNER JOIN sys.schemas AS schemaInfo
    ON schemaInfo.schema_id = objectInfo.schema_id
ORDER BY objectInfo.name;

PRINT '1782 SALESJACK PRODUCTION OBJECT VERIFICATION: PASSED';
GO

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
