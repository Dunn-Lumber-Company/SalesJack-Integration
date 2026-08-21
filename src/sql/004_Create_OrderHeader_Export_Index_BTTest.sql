USE [bttest];
GO

/*
    File:        004_Create_OrderHeader_Export_Index_BTTest.sql
    Purpose:     Support DateTimeLastModified range selection for OrderPackage.
    Environment: BTTest only.
*/

IF NOT EXISTS
(
    SELECT 1
    FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.OrderHeader')
      AND name = N'IX_SalesJack_OrderHeader_DateTimeLastModified'
)
BEGIN
    CREATE NONCLUSTERED INDEX IX_SalesJack_OrderHeader_DateTimeLastModified
        ON dbo.OrderHeader
        (
            DateTimeLastModified ASC,
            OrderID ASC
        )
        WITH
        (
            ONLINE = OFF,
            SORT_IN_TEMPDB = OFF,
            MAXDOP = 2
        );

    PRINT 'Created IX_SalesJack_OrderHeader_DateTimeLastModified.';
END
ELSE
BEGIN
    PRINT 'IX_SalesJack_OrderHeader_DateTimeLastModified already exists. No change made.';
END;
GO
