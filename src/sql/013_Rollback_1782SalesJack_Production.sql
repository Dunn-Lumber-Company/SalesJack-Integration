USE [btprod];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF UPPER(CONVERT(sysname, SERVERPROPERTY('MachineName'))) <> N'AZ-SQLW22-01'
BEGIN
    THROW 51090, 'This script may run only on AZ-SQLW22-01.', 1;
END;
GO

/*
    File:        013_Rollback_1782SalesJack_Production.sql
    Purpose:     Remove only the production objects created for SalesJack.
    Environment: Production btprod.

    Run only after the SalesJack jobs are disabled and no export is active.
*/

IF OBJECT_ID(N'dbo.1782SalesJackDataExport', N'P') IS NOT NULL
BEGIN
    DROP PROCEDURE [dbo].[1782SalesJackDataExport];
END;

IF OBJECT_ID(N'dbo.1782SalesJackWriteCsv', N'P') IS NOT NULL
BEGIN
    DROP PROCEDURE [dbo].[1782SalesJackWriteCsv];
END;

IF OBJECT_ID(N'dbo.1782SalesJackCsvText', N'FN') IS NOT NULL
BEGIN
    DROP FUNCTION [dbo].[1782SalesJackCsvText];
END;

IF EXISTS
(
    SELECT 1
    FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.OrderHeader')
      AND name = N'1782IX_OrderHeader_DateTimeLastModified'
)
BEGIN
    DROP INDEX [1782IX_OrderHeader_DateTimeLastModified]
        ON dbo.OrderHeader;
END;

PRINT '1782 SALESJACK PRODUCTION ROLLBACK: COMPLETED';
GO
