USE [btprod]
GO

/****** Object: StoredProcedure [dbo].[1782SalesJackDataExport]  Environment: production ******/
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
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
    File:        010_Create_1782SalesJackDataExport_Production.sql
    Procedure:   dbo.1782SalesJackDataExport
    Purpose:     Add the Phase 7 SalesAnalysis3 RANGE_REPLACE dataset to the
                 existing SalesJack exports.
    Environment: production only.

    Prerequisite:
      Run 008_Create_1782SalesJackCsvText_Production.sql and 009_Create_1782SalesJackWriteCsv_Production.sql first.

    Phase 1 datasets:
      Branch, CustomerType, Department, Job, OrderStatus, Per, ProductType,
      Region, SalesRep, SaleType, SellPriceProfile, SellPriceRule, SupplierType

    Phase 2 datasets:
      Supplier, ProductGroup, Customer, CustomerAddress, CustomerContact, Users

    Phase 3 dataset:
      Product

    Phase 4 dataset:
      PurchaseOrderHeader

    Phase 5 package:
      InvoiceHeader and InvoiceLine for an explicit InvoiceDate range

    Phase 6 package:
      OrderHeader is exported nightly as a complete replacement because
      InvoiceID can change without DateTimeLastModified changing. OrderLine
      and OrderLinePriceInfo remain selected by an explicit parent
      OrderHeader.DateTimeLastModified range

      OrderHeader.CustomerRef is appended as the last OrderHeader column
      (2026-11-23, SalesJack request) so existing column positions are unchanged.

    Phase 7 dataset:
      Complete SalesAnalysis3 rows for an explicit DocumentDate range.
      Exact duplicate rows are preserved.

    This is the production counterpart of the validated nonproduction procedure.
*/

CREATE OR ALTER PROCEDURE [dbo].[1782SalesJackDataExport]
    @ExportData         varchar(50)  = 'ALL',
    @IncrementalExport  bit          = 0,
    @DataExportDateFrom datetime2(0) = NULL,
    @RangeStart         date         = NULL,
    @RangeEndExclusive  date         = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE
        @ApplicationLockResult int,
        @RunTimestamp          char(14),
        @RangeQualifier        varchar(200);

    IF OBJECT_ID(N'dbo.[1782SalesJackCsvText]', N'FN') IS NULL
       OR OBJECT_ID(N'dbo.[1782SalesJackWriteCsv]', N'P') IS NULL
    BEGIN
        RAISERROR('SalesJack CSV helpers are missing. Run production scripts 008 and 009 first.', 16, 1);
        RETURN;
    END;

    IF @ExportData NOT IN
    (
        'ALL',
        'PHASE1',
        'PHASE2',
        'PHASE3',
        'PHASE4',
        'Branch',
        'CustomerType',
        'Department',
        'Job',
        'OrderStatus',
        'Per',
        'ProductType',
        'Region',
        'SalesRep',
        'SaleType',
        'SellPriceProfile',
        'SellPriceRule',
        'SupplierType',
        'Supplier',
        'ProductGroup',
        'Customer',
        'CustomerAddress',
        'CustomerContact',
        'Users',
        'Product',
        'PurchaseOrderHeader',
        'OrderHeader',
        'InvoicePackage',
        'OrderPackage',
        'OrderChildPackage',
        'SalesAnalysis3'
    )
    BEGIN
        RAISERROR('Unsupported SalesJack @ExportData value.', 16, 1);
        RETURN;
    END;

    IF @ExportData IN ('InvoicePackage', 'OrderPackage', 'OrderChildPackage', 'SalesAnalysis3')
       AND
       (
           @RangeStart IS NULL
           OR @RangeEndExclusive IS NULL
           OR @RangeStart >= @RangeEndExclusive
       )
    BEGIN
        RAISERROR('The selected package requires @RangeStart earlier than @RangeEndExclusive.', 16, 1);
        RETURN;
    END;

    EXEC @ApplicationLockResult = sys.sp_getapplock
        @Resource = N'1782SalesJackDataExport',
        @LockMode = N'Exclusive',
        @LockOwner = N'Session',
        @LockTimeout = 0;

    IF @ApplicationLockResult < 0
    BEGIN
        RAISERROR('Another SalesJack export is already running.', 16, 1);
        RETURN;
    END;

    SET @RunTimestamp =
        REPLACE
        (
            REPLACE
            (
                REPLACE(CONVERT(char(19), SYSDATETIME(), 120), '-', ''),
                ':',
                ''
            ),
            ' ',
            ''
        );

    IF @ExportData = 'InvoicePackage'
    BEGIN
        SET @RangeQualifier =
              'RANGE_'
            + CONVERT(char(8), @RangeStart, 112)
            + '_'
            + CONVERT(char(8), @RangeEndExclusive, 112);
    END;

    IF @ExportData IN ('OrderPackage', 'OrderChildPackage')
    BEGIN
        SET @RangeQualifier =
              'MODIFIED_'
            + CONVERT(char(8), @RangeStart, 112)
            + '_'
            + CONVERT(char(8), @RangeEndExclusive, 112);
    END;

    IF @ExportData = 'SalesAnalysis3'
    BEGIN
        SET @RangeQualifier =
              'RANGE_'
            + CONVERT(char(8), @RangeStart, 112)
            + '_'
            + CONVERT(char(8), @RangeEndExclusive, 112);
    END;

    BEGIN TRY
        DROP TABLE IF EXISTS ##SalesJack1782ExportLines;

        CREATE TABLE ##SalesJack1782ExportLines
        (
            SortOrder bigint        NOT NULL PRIMARY KEY CLUSTERED,
            CsvLine   nvarchar(max) NOT NULL
        );

        /* ------------------------------------------------------------
           Branch
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'PHASE1', 'Branch')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY b.BranchID),
                CONCAT
                (
                    CONVERT(nvarchar(30), b.BranchID), N',',
                    COALESCE(CONVERT(nvarchar(30), b.RegionID), N''), N',',
                    dbo.[1782SalesJackCsvText](b.Name), N',',
                    dbo.[1782SalesJackCsvText](b.Address1), N',',
                    dbo.[1782SalesJackCsvText](b.Address2), N',',
                    dbo.[1782SalesJackCsvText](b.Address3), N',',
                    dbo.[1782SalesJackCsvText](b.City), N',',
                    dbo.[1782SalesJackCsvText](b.County), N',',
                    dbo.[1782SalesJackCsvText](b.Telephone1), N',',
                    dbo.[1782SalesJackCsvText](b.Telephone2), N',',
                    CONVERT(nvarchar(5), b.Deleted), N',',
                    COALESCE(CONVERT(nvarchar(33), b.DateTimeCreated, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), b.DateTimeLastModified, 126), N'')
                )
            FROM dbo.Branch AS b;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Branch',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'BranchID,RegionID,Name,Address1,Address2,Address3,City,County,Telephone1,Telephone2,Deleted,DateTimeCreated,DateTimeLastModified',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'BranchID';
        END;

        /* ------------------------------------------------------------
           CustomerType
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'PHASE1', 'CustomerType')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY ct.CustomerTypeID),
                CONCAT
                (
                    CONVERT(nvarchar(30), ct.CustomerTypeID), N',',
                    dbo.[1782SalesJackCsvText](LTRIM(RTRIM(ct.CustomerTypeCode))), N',',
                    dbo.[1782SalesJackCsvText](LTRIM(RTRIM(ct.Name))), N',',
                    CONVERT(nvarchar(5), ct.Deleted), N',',
                    dbo.[1782SalesJackCsvText]
                    (
                        CASE WHEN ct.CustomerTypeLevel1 IS NULL THEN NULL
                             ELSE LTRIM(RTRIM(ct.CustomerTypeLevel1)) END
                    ), N',',
                    dbo.[1782SalesJackCsvText]
                    (
                        CASE WHEN ct.CustomerTypeLevel2 IS NULL THEN NULL
                             ELSE LTRIM(RTRIM(ct.CustomerTypeLevel2)) END
                    )
                )
            FROM dbo.CustomerType AS ct;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'CustomerType',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'CustomerTypeID,CustomerTypeCode,Name,Deleted,CustomerTypeLevel1,CustomerTypeLevel2',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'CustomerTypeID';
        END;

        /* ------------------------------------------------------------
           Department. A zero-row source produces a valid header-only CSV.
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'PHASE1', 'Department')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY d.DepartmentID),
                CONCAT
                (
                    CONVERT(nvarchar(30), d.DepartmentID), N',',
                    dbo.[1782SalesJackCsvText](d.Name), N',',
                    CONVERT(nvarchar(5), d.Deleted)
                )
            FROM dbo.Department AS d;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Department',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'DepartmentID,Name,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'DepartmentID';
        END;

        /* Job */
        IF @ExportData IN ('ALL', 'PHASE1', 'Job')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY j.JobID),
                CONCAT
                (
                    CONVERT(nvarchar(30), j.JobID), N',',
                    dbo.[1782SalesJackCsvText](j.JobReference), N',',
                    CONVERT(nvarchar(5), j.Deleted)
                )
            FROM dbo.Job AS j;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Job',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'JobID,JobReference,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'JobID';
        END;

        /* OrderStatus */
        IF @ExportData IN ('ALL', 'PHASE1', 'OrderStatus')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY os.OrderStatusID),
                CONCAT
                (
                    CONVERT(nvarchar(30), os.OrderStatusID), N',',
                    dbo.[1782SalesJackCsvText](os.Name)
                )
            FROM dbo.OrderStatus AS os;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'OrderStatus',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'OrderStatusID,Name',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'OrderStatusID';
        END;

        /* Per */
        IF @ExportData IN ('ALL', 'PHASE1', 'Per')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY p.PerID),
                CONCAT
                (
                    CONVERT(nvarchar(30), p.PerID), N',',
                    dbo.[1782SalesJackCsvText](p.Name), N',',
                    CONVERT(nvarchar(5), p.Deleted)
                )
            FROM dbo.Per AS p;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Per',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'PerID,Name,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'PerID';
        END;

        /* ProductType */
        IF @ExportData IN ('ALL', 'PHASE1', 'ProductType')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY pt.ProductType),
                CONCAT
                (
                    CONVERT(nvarchar(30), pt.ProductType), N',',
                    dbo.[1782SalesJackCsvText](pt.Name)
                )
            FROM dbo.ProductType AS pt;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'ProductType',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'ProductType,Name',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'ProductType';
        END;

        /* Region. Deleted is unavailable and is emitted as a NULL placeholder. */
        IF @ExportData IN ('ALL', 'PHASE1', 'Region')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY r.RegionID),
                CONCAT
                (
                    CONVERT(nvarchar(30), r.RegionID), N',',
                    dbo.[1782SalesJackCsvText](r.Name), N',',
                    N''
                )
            FROM dbo.Region AS r;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Region',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'RegionID,Name,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'RegionID';
        END;

        /* SalesRep */
        IF @ExportData IN ('ALL', 'PHASE1', 'SalesRep')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY sr.SalesRepID),
                CONCAT
                (
                    CONVERT(nvarchar(30), sr.SalesRepID), N',',
                    CONVERT(nvarchar(5), sr.Deleted), N',',
                    dbo.[1782SalesJackCsvText](sr.SalesRepCode), N',',
                    dbo.[1782SalesJackCsvText](sr.Name), N',',
                    COALESCE(CONVERT(nvarchar(30), sr.DepartmentID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sr.UserID), N'')
                )
            FROM dbo.SalesRep AS sr;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'SalesRep',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'SalesRepID,Deleted,SalesRepCode,Name,DepartmentID,UserID',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'SalesRepID';
        END;

        /* SaleType */
        IF @ExportData IN ('ALL', 'PHASE1', 'SaleType')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY st.SaleTypeID),
                CONCAT
                (
                    CONVERT(nvarchar(30), st.SaleTypeID), N',',
                    dbo.[1782SalesJackCsvText](st.Name)
                )
            FROM dbo.SaleType AS st;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'SaleType',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'SaleTypeID,Name',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'SaleTypeID';
        END;

        /* SellPriceProfile */
        IF @ExportData IN ('ALL', 'PHASE1', 'SellPriceProfile')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY spp.SellPriceProfileID),
                CONCAT
                (
                    CONVERT(nvarchar(30), spp.SellPriceProfileID), N',',
                    dbo.[1782SalesJackCsvText](spp.Name), N',',
                    CONVERT(nvarchar(5), spp.Deleted)
                )
            FROM dbo.SellPriceProfile AS spp;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'SellPriceProfile',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'SellPriceProfileID,Name,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'SellPriceProfileID';
        END;

        /* SellPriceRule */
        IF @ExportData IN ('ALL', 'PHASE1', 'SellPriceRule')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY spr.SellPriceRuleID),
                CONCAT
                (
                    CONVERT(nvarchar(30), spr.SellPriceRuleID), N',',
                    dbo.[1782SalesJackCsvText](spr.Description)
                )
            FROM dbo.SellPriceRule AS spr;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'SellPriceRule',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'SellPriceRuleID,Description',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'SellPriceRuleID';
        END;

        /* SupplierType */
        IF @ExportData IN ('ALL', 'PHASE1', 'SupplierType')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY st.SupplierTypeID),
                CONCAT
                (
                    CONVERT(nvarchar(30), st.SupplierTypeID), N',',
                    dbo.[1782SalesJackCsvText](st.SupplierTypeCode), N',',
                    dbo.[1782SalesJackCsvText](st.Name), N',',
                    CONVERT(nvarchar(5), st.Deleted)
                )
            FROM dbo.SupplierType AS st;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'SupplierType',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'SupplierTypeID,SupplierTypeCode,Name,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'SupplierTypeID';
        END;

        /* ------------------------------------------------------------
           Phase 2: Supplier
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'PHASE2', 'Supplier')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY s.SupplierID),
                CONCAT
                (
                    CONVERT(nvarchar(30), s.SupplierID), N',',
                    dbo.[1782SalesJackCsvText](s.SupplierCode), N',',
                    COALESCE(CONVERT(nvarchar(30), s.SupplierTypeID), N''), N',',
                    dbo.[1782SalesJackCsvText](s.Name), N',',
                    dbo.[1782SalesJackCsvText](s.FullName), N',',
                    dbo.[1782SalesJackCsvText](s.Address1), N',',
                    dbo.[1782SalesJackCsvText](s.Address2), N',',
                    dbo.[1782SalesJackCsvText](s.Address3), N',',
                    dbo.[1782SalesJackCsvText](s.City), N',',
                    dbo.[1782SalesJackCsvText](s.County), N',',
                    dbo.[1782SalesJackCsvText](s.Country), N',',
                    COALESCE(CONVERT(nvarchar(33), s.DateTimeCreated, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), s.DateTimeLastModified, 126), N'')
                )
            FROM dbo.Supplier AS s;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Supplier',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'SupplierID,SupplierCode,SupplierTypeID,Name,FullName,Address1,Address2,Address3,City,County,Country,DateTimeCreated,DateTimeLastModified',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'SupplierID';
        END;

        /* ProductGroup. RoundingRule and RoundingOption do not exist. */
        IF @ExportData IN ('ALL', 'PHASE2', 'ProductGroup')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY pg.ProductGroupID),
                CONCAT
                (
                    CONVERT(nvarchar(30), pg.ProductGroupID), N',',
                    COALESCE(CONVERT(nvarchar(30), pg.ParentID), N''), N',',
                    dbo.[1782SalesJackCsvText](pg.Name), N',',
                    dbo.[1782SalesJackCsvText](pg.Description), N',',
                    COALESCE(CONVERT(nvarchar(30), pg.Level1ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), pg.Level2ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), pg.Level3ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), pg.Level4ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), pg.Level5ID), N''), N',',
                    CONVERT(nvarchar(5), pg.Deleted)
                )
            FROM dbo.ProductGroup AS pg;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'ProductGroup',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'ProductGroupID,ParentID,Name,Description,Level1ID,Level2ID,Level3ID,Level4ID,Level5ID,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'ProductGroupID';
        END;

        /* Customer. Five unavailable vendor fields are emitted as NULL placeholders. */
        IF @ExportData IN ('ALL', 'PHASE2', 'Customer')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY c.CustomerID),
                CONCAT
                (
                    CONVERT(nvarchar(30), c.CustomerID), N',',
                    dbo.[1782SalesJackCsvText](c.CustomerCode), N',',
                    dbo.[1782SalesJackCsvText](c.Name), N',',
                    dbo.[1782SalesJackCsvText](c.FullName), N',',
                    dbo.[1782SalesJackCsvText](c.ShortName), N',',
                    COALESCE(CONVERT(nvarchar(30), c.CustomerTypeID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), c.CustomerStatus), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), c.CompanyTypeID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), c.HomeBranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), c.SalesRepID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), c.SellPriceProfileID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), c.GroupAccountParentID), N''), N',',
                    dbo.[1782SalesJackCsvText](c.ContactName), N',',
                    dbo.[1782SalesJackCsvText](c.ContactNumber), N',',
                    dbo.[1782SalesJackCsvText](c.EmailAddress), N',',
                    dbo.[1782SalesJackCsvText](c.Telephone1), N',',
                    dbo.[1782SalesJackCsvText](c.Telephone2), N',',
                    dbo.[1782SalesJackCsvText](c.WebAddress), N',',
                    dbo.[1782SalesJackCsvText](c.Address1), N',',
                    dbo.[1782SalesJackCsvText](c.Address2), N',',
                    dbo.[1782SalesJackCsvText](c.Address3), N',',
                    dbo.[1782SalesJackCsvText](c.City), N',',
                    dbo.[1782SalesJackCsvText](c.County), N',',
                    dbo.[1782SalesJackCsvText](c.PostCode), N',',
                    dbo.[1782SalesJackCsvText](c.Country), N',',
                    COALESCE(CONVERT(nvarchar(33), c.DateTimeCreated, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), c.DateTimeLastModified, 126), N''), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), c.Notes)), N',',
                    CONVERT(nvarchar(5), c.Deleted), N',',
                    N'', N',',
                    N'', N',',
                    N'', N',',
                    N'', N',',
                    N''
                )
            FROM dbo.Customer AS c;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Customer',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'CustomerID,CustomerCode,Name,FullName,ShortName,CustomerTypeID,CustomerStatus,CompanyTypeID,HomeBranchID,SalesRepID,SellPriceProfileID,GroupAccountParentID,ContactName,ContactNumber,EmailAddress,Telephone1,Telephone2,WebAddress,Address1,Address2,Address3,City,County,PostCode,Country,DateTimeCreated,DateTimeLastModified,Notes,Deleted,Group2,Group3,LanguageID,CreatedByID,FirstPurchaseDate',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'CustomerID';
        END;

        /* CustomerAddress */
        IF @ExportData IN ('ALL', 'PHASE2', 'CustomerAddress')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY ca.CustomerAddressID),
                CONCAT
                (
                    CONVERT(nvarchar(30), ca.CustomerAddressID), N',',
                    COALESCE(CONVERT(nvarchar(30), ca.CustomerID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ca.JobID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ca.SalesRepID), N''), N',',
                    dbo.[1782SalesJackCsvText](ca.Address1), N',',
                    dbo.[1782SalesJackCsvText](ca.Address2), N',',
                    dbo.[1782SalesJackCsvText](ca.Address3), N',',
                    dbo.[1782SalesJackCsvText](ca.City), N',',
                    dbo.[1782SalesJackCsvText](ca.County), N',',
                    dbo.[1782SalesJackCsvText](ca.PostCode), N',',
                    dbo.[1782SalesJackCsvText](ca.Country), N',',
                    dbo.[1782SalesJackCsvText](ca.Telephone1), N',',
                    dbo.[1782SalesJackCsvText](ca.Telephone2), N',',
                    dbo.[1782SalesJackCsvText](ca.EmailAddress), N',',
                    CONVERT(nvarchar(5), ca.Deleted)
                )
            FROM dbo.CustomerAddress AS ca;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'CustomerAddress',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'CustomerAddressID,CustomerID,JobID,SalesRepID,Address1,Address2,Address3,City,County,PostCode,Country,Telephone1,Telephone2,EmailAddress,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'CustomerAddressID';
        END;

        /* CustomerContact */
        IF @ExportData IN ('ALL', 'PHASE2', 'CustomerContact')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY cc.CustomerContactID),
                CONCAT
                (
                    CONVERT(nvarchar(30), cc.CustomerContactID), N',',
                    COALESCE(CONVERT(nvarchar(30), cc.CustomerID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), cc.AddressID), N''), N',',
                    dbo.[1782SalesJackCsvText](cc.Name), N',',
                    dbo.[1782SalesJackCsvText](cc.FirstName), N',',
                    dbo.[1782SalesJackCsvText](cc.LastName), N',',
                    dbo.[1782SalesJackCsvText](cc.JobTitle), N',',
                    dbo.[1782SalesJackCsvText](cc.Telephone), N',',
                    dbo.[1782SalesJackCsvText](cc.Mobile), N',',
                    dbo.[1782SalesJackCsvText](cc.Email), N',',
                    dbo.[1782SalesJackCsvText](cc.WebAddress), N',',
                    COALESCE(CONVERT(nvarchar(33), cc.DateTimeModified, 126), N''), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), cc.Notes)), N',',
                    CONVERT(nvarchar(5), cc.Deleted)
                )
            FROM dbo.CustomerContact AS cc;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'CustomerContact',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'CustomerContactID,CustomerID,AddressID,Name,FirstName,LastName,JobTitle,Telephone,Mobile,Email,WebAddress,DateTimeModified,Notes,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'CustomerContactID';
        END;

        /* Users. Authentication, authorization, image, signature, and notes
           fields are intentionally excluded. LanguageID is emitted as a
           NULL placeholder because it is unavailable in Dunn's schema. */
        IF @ExportData IN ('ALL', 'PHASE2', 'Users')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY u.UserID),
                CONCAT
                (
                    CONVERT(nvarchar(30), u.UserID), N',',
                    dbo.[1782SalesJackCsvText](u.UserName), N',',
                    dbo.[1782SalesJackCsvText](u.Name), N',',
                    dbo.[1782SalesJackCsvText](u.FirstName), N',',
                    dbo.[1782SalesJackCsvText](u.LastName), N',',
                    dbo.[1782SalesJackCsvText](u.Title), N',',
                    dbo.[1782SalesJackCsvText](u.JobTitle), N',',
                    COALESCE(CONVERT(nvarchar(30), u.UserType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), u.DepartmentID), N''), N',',
                    dbo.[1782SalesJackCsvText](u.EmailAddress), N',',
                    CONVERT(nvarchar(5), u.Deleted), N',',
                    N''
                )
            FROM dbo.Users AS u;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Users',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'UserID,UserName,Name,FirstName,LastName,Title,JobTitle,UserType,DepartmentID,EmailAddress,Deleted,LanguageID',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'UserID';
        END;

        /* ------------------------------------------------------------
           Phase 3: Product

           Initial operating mode is FULL_REPLACE. This deliberately avoids
           depending on DateTimeLastModified until production runtime and
           deletion behavior have been measured.
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'PHASE3', 'Product')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY p.ProductID),
                CONCAT
                (
                    CONVERT(nvarchar(30), p.ProductID), N',',
                    dbo.[1782SalesJackCsvText](p.ProductCode), N',',
                    dbo.[1782SalesJackCsvText](p.Description), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), p.FullDescription)), N',',
                    dbo.[1782SalesJackCsvText](p.ShortDescription), N',',
                    COALESCE(CONVERT(nvarchar(30), p.ProductType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), p.ProductGroupID), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), p.DateTimeCreated, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), p.DateTimeLastModified, 126), N''), N',',
                    CONVERT(nvarchar(5), p.Deleted)
                )
            FROM dbo.Product AS p;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'Product',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'ProductID,ProductCode,Description,FullDescription,ShortDescription,ProductType,ProductGroupID,DateTimeCreated,DateTimeLastModified,Deleted',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'ProductID';
        END;

        /* ------------------------------------------------------------
           Phase 4: PurchaseOrderHeader

           The approved outbound contract contains only three fields.
           A complete replacement is operationally simpler and preserves an
           exact current copy without watermark or delete-detection state.
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'PHASE4', 'PurchaseOrderHeader')
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY poh.PurchaseOrderID),
                CONCAT
                (
                    CONVERT(nvarchar(30), poh.PurchaseOrderID), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(100), poh.PurchaseOrderNumber)), N',',
                    COALESCE(CONVERT(nvarchar(33), poh.DateTimeLastModified, 126), N'')
                )
            FROM dbo.PurchaseOrderHeader AS poh;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'PurchaseOrderHeader',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'PurchaseOrderID,PurchaseOrderNumber,DateTimeLastModified',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'PurchaseOrderID';
        END;

        /* ------------------------------------------------------------
           Phase 5: InvoiceHeader and InvoiceLine RANGE_REPLACE package

           Both files share the same range qualifier and run timestamp.
           InvoiceLine includes InvoiceID so SalesJack can validate and apply
           the parent-child package atomically.
           ------------------------------------------------------------ */
        IF @ExportData = 'InvoicePackage'
        BEGIN
            DROP TABLE IF EXISTS #SelectedInvoices;

            SELECT ih.InvoiceID
            INTO #SelectedInvoices
            FROM dbo.InvoiceHeader AS ih
            WHERE ih.InvoiceDate >= @RangeStart
              AND ih.InvoiceDate <  @RangeEndExclusive;

            CREATE UNIQUE CLUSTERED INDEX CX_SelectedInvoices
                ON #SelectedInvoices (InvoiceID);

            /* InvoiceHeader */
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY ih.InvoiceID),
                CONCAT
                (
                    CONVERT(nvarchar(30), ih.InvoiceID), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(100), ih.InvoiceNumber)), N',',
                    COALESCE(CONVERT(nvarchar(10), ih.InvoiceDate, 23), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ih.OrderID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ih.CustomerID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ih.BranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ih.TotalAmount), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ih.TotalCost), N''), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), ih.InvoiceAddress)), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), ih.DeliveryAddress)), N',',
                    COALESCE(CONVERT(nvarchar(33), ih.DateTimeCreated, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), ih.DateTimeApproved, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), ih.DateTimeReleased, 126), N''), N',',
                    CONVERT(nvarchar(5), ih.Deleted)
                )
            FROM dbo.InvoiceHeader AS ih
            INNER JOIN #SelectedInvoices AS selected
                ON selected.InvoiceID = ih.InvoiceID;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'InvoiceHeader',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'InvoiceID,InvoiceNumber,InvoiceDate,OrderID,CustomerID,BranchID,TotalAmount,TotalCost,InvoiceAddress,DeliveryAddress,DateTimeCreated,DateTimeApproved,DateTimeReleased,Deleted',
                @ExportMode = 'RANGE_REPLACE',
                @PrimaryKeyColumns = 'InvoiceID',
                @FileQualifier = @RangeQualifier;

            /* InvoiceLine */
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY il.InvoiceID, il.InvoiceLineID),
                CONCAT
                (
                    CONVERT(nvarchar(30), il.InvoiceID), N',',
                    CONVERT(nvarchar(30), il.InvoiceLineID), N',',
                    COALESCE(CONVERT(nvarchar(30), il.OrderLineID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), il.PerID), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), il.Quantity), N'')
                )
            FROM dbo.InvoiceLine AS il
            INNER JOIN #SelectedInvoices AS selected
                ON selected.InvoiceID = il.InvoiceID;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'InvoiceLine',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'InvoiceID,InvoiceLineID,OrderLineID,PerID,Quantity',
                @ExportMode = 'RANGE_REPLACE',
                @PrimaryKeyColumns = 'InvoiceLineID',
                @FileQualifier = @RangeQualifier;

            DROP TABLE #SelectedInvoices;
        END;

        /* ------------------------------------------------------------
           OrderHeader FULL_REPLACE

           InvoiceID on OrderHeader can change without DateTimeLastModified
           changing. Export the full header table nightly so SalesJack receives
           current invoicing state even when BisTrack does not advance the
           modified timestamp.
           ------------------------------------------------------------ */
        IF @ExportData IN ('ALL', 'OrderHeader')
        BEGIN
            /* OrderHeader */
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY oh.OrderID),
                CONCAT
                (
                    CONVERT(nvarchar(30), oh.OrderID), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(100), oh.OrderNumber)), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.OrderType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.OrderStatus), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.CustomerID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.BranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.SalesRepID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.UserID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.ContactID), N''), N',',
                    dbo.[1782SalesJackCsvText](oh.ContactName), N',',
                    dbo.[1782SalesJackCsvText](oh.ContactNumber), N',',
                    dbo.[1782SalesJackCsvText](oh.ContactEmailAddress), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.SaleType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), oh.InvoiceID), N''), N',',
                    COALESCE(CONVERT(nvarchar(5), oh.Invoiced), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), oh.TotalSellPrice), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), oh.TotalMargin), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DateRequired, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DeliveryDate, 126), N''), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), oh.DeliveryAddress)), N',',
                    dbo.[1782SalesJackCsvText](oh.DeliveryAddressLine1), N',',
                    dbo.[1782SalesJackCsvText](oh.DeliveryAddressLine2), N',',
                    dbo.[1782SalesJackCsvText](oh.DeliveryAddressLine3), N',',
                    dbo.[1782SalesJackCsvText](oh.DeliveryCity), N',',
                    dbo.[1782SalesJackCsvText](oh.DeliveryCounty), N',',
                    dbo.[1782SalesJackCsvText](oh.DeliveryPostCode), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DateTimeCreated, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DateTimeLastModified, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DateTimeApproved, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DateTimeQuoteAccepted, 126), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), oh.DateTimeQuoteRejected, 126), N''), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), oh.Notes)), N',',
                    CONVERT(nvarchar(5), oh.Deleted), N',',
                    dbo.[1782SalesJackCsvText](oh.CustomerRef)
                )
            FROM dbo.OrderHeader AS oh;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'OrderHeader',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'OrderID,OrderNumber,OrderType,OrderStatus,CustomerID,BranchID,SalesRepID,UserID,ContactID,ContactName,ContactNumber,ContactEmailAddress,SaleType,InvoiceID,Invoiced,TotalSellPrice,TotalMargin,DateRequired,DeliveryDate,DeliveryAddress,DeliveryAddressLine1,DeliveryAddressLine2,DeliveryAddressLine3,DeliveryCity,DeliveryCounty,DeliveryPostCode,DateTimeCreated,DateTimeLastModified,DateTimeApproved,DateTimeQuoteAccepted,DateTimeQuoteRejected,Notes,Deleted,CustomerRef',
                @ExportMode = 'FULL_REPLACE',
                @PrimaryKeyColumns = 'OrderID';

        END;

        /* ------------------------------------------------------------
           Phase 6: OrderPackage and OrderChildPackage BUNDLE_REPLACE package.

           The range selects parent headers by DateTimeLastModified. OrderPackage
           includes a range-scoped OrderHeader manifest so SalesJack can clear
           stale child rows even when a selected order now has no child rows.
           OrderChildPackage emits only child rows and is used by the normal
           nightly package where the full OrderHeader file is already present.
           OrderLine.RequiresStock is emitted as a NULL placeholder because
           it is unavailable in Dunn's BisTrack schema.
           ------------------------------------------------------------ */
        IF @ExportData IN ('OrderPackage', 'OrderChildPackage')
        BEGIN
            DROP TABLE IF EXISTS #SelectedOrders;

            SELECT oh.OrderID
            INTO #SelectedOrders
            FROM dbo.OrderHeader AS oh
            WHERE oh.DateTimeLastModified >= @RangeStart
              AND oh.DateTimeLastModified <  @RangeEndExclusive;

            CREATE UNIQUE CLUSTERED INDEX CX_SelectedOrders
                ON #SelectedOrders (OrderID);

            IF @ExportData = 'OrderPackage'
            BEGIN
                /* OrderHeader manifest */
                TRUNCATE TABLE ##SalesJack1782ExportLines;

                INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
                SELECT
                    ROW_NUMBER() OVER (ORDER BY oh.OrderID),
                    CONCAT
                    (
                        CONVERT(nvarchar(30), oh.OrderID), N',',
                        dbo.[1782SalesJackCsvText](CONVERT(nvarchar(100), oh.OrderNumber)), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.OrderType), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.OrderStatus), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.CustomerID), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.BranchID), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.SalesRepID), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.UserID), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.ContactID), N''), N',',
                        dbo.[1782SalesJackCsvText](oh.ContactName), N',',
                        dbo.[1782SalesJackCsvText](oh.ContactNumber), N',',
                        dbo.[1782SalesJackCsvText](oh.ContactEmailAddress), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.SaleType), N''), N',',
                        COALESCE(CONVERT(nvarchar(30), oh.InvoiceID), N''), N',',
                        COALESCE(CONVERT(nvarchar(5), oh.Invoiced), N''), N',',
                        COALESCE(CONVERT(nvarchar(60), oh.TotalSellPrice), N''), N',',
                        COALESCE(CONVERT(nvarchar(60), oh.TotalMargin), N''), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DateRequired, 126), N''), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DeliveryDate, 126), N''), N',',
                        dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), oh.DeliveryAddress)), N',',
                        dbo.[1782SalesJackCsvText](oh.DeliveryAddressLine1), N',',
                        dbo.[1782SalesJackCsvText](oh.DeliveryAddressLine2), N',',
                        dbo.[1782SalesJackCsvText](oh.DeliveryAddressLine3), N',',
                        dbo.[1782SalesJackCsvText](oh.DeliveryCity), N',',
                        dbo.[1782SalesJackCsvText](oh.DeliveryCounty), N',',
                        dbo.[1782SalesJackCsvText](oh.DeliveryPostCode), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DateTimeCreated, 126), N''), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DateTimeLastModified, 126), N''), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DateTimeApproved, 126), N''), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DateTimeQuoteAccepted, 126), N''), N',',
                        COALESCE(CONVERT(nvarchar(33), oh.DateTimeQuoteRejected, 126), N''), N',',
                        dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), oh.Notes)), N',',
                        CONVERT(nvarchar(5), oh.Deleted), N',',
                        dbo.[1782SalesJackCsvText](oh.CustomerRef)
                    )
                FROM dbo.OrderHeader AS oh
                INNER JOIN #SelectedOrders AS selected
                    ON selected.OrderID = oh.OrderID;

                EXEC dbo.[1782SalesJackWriteCsv]
                    @DatasetName = N'OrderHeader',
                    @RunTimestamp = @RunTimestamp,
                    @HeaderLine = 'OrderID,OrderNumber,OrderType,OrderStatus,CustomerID,BranchID,SalesRepID,UserID,ContactID,ContactName,ContactNumber,ContactEmailAddress,SaleType,InvoiceID,Invoiced,TotalSellPrice,TotalMargin,DateRequired,DeliveryDate,DeliveryAddress,DeliveryAddressLine1,DeliveryAddressLine2,DeliveryAddressLine3,DeliveryCity,DeliveryCounty,DeliveryPostCode,DateTimeCreated,DateTimeLastModified,DateTimeApproved,DateTimeQuoteAccepted,DateTimeQuoteRejected,Notes,Deleted,CustomerRef',
                    @ExportMode = 'BUNDLE_REPLACE',
                    @PrimaryKeyColumns = 'OrderID',
                    @FileQualifier = @RangeQualifier;
            END;

            /* OrderLine */
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY ol.OrderID, ol.OrderLineID),
                CONCAT
                (
                    CONVERT(nvarchar(30), ol.OrderLineID), N',',
                    CONVERT(nvarchar(30), ol.OrderID), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.ProductID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.BranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.SaleType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.InvoiceID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.PurchaseOrderID), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.Quantity), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.QuantityConfirmed), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.QuantityDelivered), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.QuantityBackOrdered), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.PurchaseOrderQuantity), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.UnitSellPrice), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.SellingPrice), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.TotalSellPrice), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.UnitCostPrice), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.TotalCostPrice), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), ol.TotalMargin), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.PricingType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.SellingPriceBand), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), ol.SellingPriceRuleID), N''), N',',
                    COALESCE(CONVERT(nvarchar(5), ol.SpecialOrder), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), ol.DateExpected, 126), N''), N',',
                    dbo.[1782SalesJackCsvText](ol.CustomerRef), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), ol.Notes)), N',',
                    dbo.[1782SalesJackCsvText](CONVERT(nvarchar(max), ol.InternalNotes)), N',',
                    N''
                )
            FROM dbo.OrderLine AS ol
            INNER JOIN #SelectedOrders AS selected
                ON selected.OrderID = ol.OrderID;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'OrderLine',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'OrderLineID,OrderID,ProductID,BranchID,SaleType,InvoiceID,PurchaseOrderID,Quantity,QuantityConfirmed,QuantityDelivered,QuantityBackOrdered,PurchaseOrderQuantity,UnitSellPrice,SellingPrice,TotalSellPrice,UnitCostPrice,TotalCostPrice,TotalMargin,PricingType,SellingPriceBand,SellingPriceRuleID,SpecialOrder,DateExpected,CustomerRef,Notes,InternalNotes,RequiresStock',
                @ExportMode = 'BUNDLE_REPLACE',
                @PrimaryKeyColumns = 'OrderLineID',
                @FileQualifier = @RangeQualifier;

            /* OrderLinePriceInfo */
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER (ORDER BY price.OrderLineID),
                CONCAT
                (
                    CONVERT(nvarchar(30), price.OrderLineID), N',',
                    COALESCE(CONVERT(nvarchar(30), price.SellPriceType), N'')
                )
            FROM dbo.OrderLinePriceInfo AS price
            INNER JOIN dbo.OrderLine AS ol
                ON ol.OrderLineID = price.OrderLineID
            INNER JOIN #SelectedOrders AS selected
                ON selected.OrderID = ol.OrderID;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'OrderLinePriceInfo',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'OrderLineID,SellPriceType',
                @ExportMode = 'BUNDLE_REPLACE',
                @PrimaryKeyColumns = 'OrderLineID',
                @FileQualifier = @RangeQualifier;

            DROP TABLE #SelectedOrders;
        END;

        /* ------------------------------------------------------------
           Phase 7: SalesAnalysis3 RANGE_REPLACE.

           DocumentDate controls the replacement range. The five-column
           combination is a validation key only. It is not unique across
           historical data, so every source row is exported and preserved.
           ------------------------------------------------------------ */
        IF @ExportData = 'SalesAnalysis3'
        BEGIN
            TRUNCATE TABLE ##SalesJack1782ExportLines;

            INSERT INTO ##SalesJack1782ExportLines (SortOrder, CsvLine)
            SELECT
                ROW_NUMBER() OVER
                (
                    ORDER BY
                        sa.DocumentDate,
                        sa.DocumentType,
                        sa.DocumentID,
                        sa.DocumentLineID,
                        sa.ProductID,
                        sa.ProductType
                ),
                CONCAT
                (
                    COALESCE(CONVERT(nvarchar(33), sa.DocumentDate, 126), N''), N',',
                    dbo.[1782SalesJackCsvText](sa.DocumentType), N',',
                    CONVERT(nvarchar(30), sa.DocumentID), N',',
                    CONVERT(nvarchar(30), sa.DocumentLineID), N',',
                    CONVERT(nvarchar(30), sa.ProductID), N',',
                    CONVERT(nvarchar(30), sa.ProductType), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.CustomerID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.CustomerAddressID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.BranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.OrderingBranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.IssuingBranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.HomeBranchID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.DepartmentID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.SaleType), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.SalesRepID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.SalesAnalysisCodeID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.ProductGroup1ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.ProductGroup2ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.ProductGroup3ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.ProductGroup4ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.ProductGroup5ID), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.ContractID), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), sa.TotalSales), N''), N',',
                    COALESCE(CONVERT(nvarchar(60), sa.TotalCost), N''), N',',
                    COALESCE(CONVERT(nvarchar(30), sa.UserID), N''), N',',
                    COALESCE(CONVERT(nvarchar(33), sa.DateTimeLastModified, 126), N'')
                )
            FROM dbo.SalesAnalysis3 AS sa
            WHERE sa.DocumentDate >= @RangeStart
              AND sa.DocumentDate <  @RangeEndExclusive;

            EXEC dbo.[1782SalesJackWriteCsv]
                @DatasetName = N'SalesAnalysis3',
                @RunTimestamp = @RunTimestamp,
                @HeaderLine = 'DocumentDate,DocumentType,DocumentID,DocumentLineID,ProductID,ProductType,CustomerID,CustomerAddressID,BranchID,OrderingBranchID,IssuingBranchID,HomeBranchID,DepartmentID,SaleType,SalesRepID,SalesAnalysisCodeID,ProductGroup1ID,ProductGroup2ID,ProductGroup3ID,ProductGroup4ID,ProductGroup5ID,ContractID,TotalSales,TotalCost,UserID,DateTimeLastModified',
                @ExportMode = 'RANGE_REPLACE',
                @PrimaryKeyColumns = 'DocumentType,DocumentID,DocumentLineID,ProductID,ProductType',
                @FileQualifier = @RangeQualifier;
        END;

        DROP TABLE ##SalesJack1782ExportLines;

        EXEC sys.sp_releaseapplock
            @Resource = N'1782SalesJackDataExport',
            @LockOwner = N'Session';
    END TRY
    BEGIN CATCH
        DECLARE @ErrorMessage nvarchar(2048) = ERROR_MESSAGE();

        IF OBJECT_ID('tempdb..##SalesJack1782ExportLines') IS NOT NULL
        BEGIN
            DROP TABLE ##SalesJack1782ExportLines;
        END;

        EXEC sys.sp_releaseapplock
            @Resource = N'1782SalesJackDataExport',
            @LockOwner = N'Session';

        RAISERROR('%s', 16, 1, @ErrorMessage);
        RETURN;
    END CATCH;
END;
GO

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
