USE [btprod];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

/*
    SET NOEXEC remains active across GO batches. If either environment check
    fails, every later batch in this file is compiled but not executed.
*/
IF UPPER(CONVERT(sysname, SERVERPROPERTY('MachineName'))) <> N'AZ-SQLW22-01'
   OR DB_NAME() <> N'btprod'
BEGIN
    RAISERROR('This script may run only on AZ-SQLW22-01 / btprod.', 16, 1);
    SET NOEXEC ON;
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

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
