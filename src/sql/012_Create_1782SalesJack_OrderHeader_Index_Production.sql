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
    File:        012_Create_1782SalesJack_OrderHeader_Index_Production.sql
    Purpose:     Support OrderHeader.DateTimeLastModified range selection.
    Environment: Production btprod.

    Change control:
      - Run only during an approved maintenance window.
      - Confirm data-file free space and transaction-log capacity first.
      - Monitor blocking, log growth, and index build progress.
*/

IF OBJECT_ID(N'dbo.OrderHeader', N'U') IS NULL
BEGIN
    THROW 51010, 'dbo.OrderHeader does not exist in btprod.', 1;
END;

IF COL_LENGTH(N'dbo.OrderHeader', N'DateTimeLastModified') IS NULL
   OR COL_LENGTH(N'dbo.OrderHeader', N'OrderID') IS NULL
BEGIN
    THROW 51011, 'OrderHeader is missing a required index column.', 1;
END;

IF NOT EXISTS
(
    SELECT 1
    FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.OrderHeader')
      AND name = N'1782IX_OrderHeader_DateTimeLastModified'
)
BEGIN
    CREATE NONCLUSTERED INDEX [1782IX_OrderHeader_DateTimeLastModified]
        ON dbo.OrderHeader
        (
            DateTimeLastModified ASC,
            OrderID ASC
        )
        WITH
        (
            ONLINE = ON
            (
                WAIT_AT_LOW_PRIORITY
                (
                    MAX_DURATION = 10 MINUTES,
                    ABORT_AFTER_WAIT = SELF
                )
            ),
            SORT_IN_TEMPDB = OFF,
            MAXDOP = 2
        );

    PRINT 'Created 1782IX_OrderHeader_DateTimeLastModified.';
END
ELSE
BEGIN
    PRINT '1782IX_OrderHeader_DateTimeLastModified already exists. No change made.';
END;
GO

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
