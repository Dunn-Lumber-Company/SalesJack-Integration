USE [btprod]
GO

/****** Object: UserDefinedFunction [dbo].[1782SalesJackCsvText]  Environment: production ******/
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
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
    File:        008_Create_1782SalesJackCsvText_Production.sql
    Purpose:     Add optional range/package qualifiers to SalesJack filenames
                 while preserving all existing FULL_REPLACE calls.

    Deployment order:
      1. Run this script in production.
      2. Run 009_Create_1782SalesJackWriteCsv_Production.sql.
      3. Run 010_Create_1782SalesJackDataExport_Production.sql.

    Operational assumptions:
      - C:\Scripts\SalesJack\Data exists on the SQL Server.
      - SQL Server Database Engine service account has Modify access.
      - xp_cmdshell and bcp are already approved for the Suppli pattern.
*/

CREATE OR ALTER FUNCTION [dbo].[1782SalesJackCsvText]
(
    @Value nvarchar(max)
)
RETURNS nvarchar(max)
AS
BEGIN
    /*
        SQL NULL       -> unquoted empty CSV field
        Empty string   -> ""
        Nonempty text  -> quoted and escaped

        CR, LF, and TAB are flattened so one source row remains one CSV row.
    */
    IF @Value IS NULL
    BEGIN
        RETURN N'';
    END;

    RETURN
          N'"'
        + REPLACE
          (
              REPLACE
              (
                  REPLACE
                  (
                      REPLACE(@Value, N'"', N'""'),
                      NCHAR(13),
                      N' '
                  ),
                  NCHAR(10),
                  N' '
              ),
              NCHAR(9),
              N' '
          )
        + N'"';
END;
GO

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
