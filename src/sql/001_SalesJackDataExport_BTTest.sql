USE [bttest]
GO

/****** Object: UserDefinedFunction [dbo].[SalesJackCsvText_Test]  Environment: BTTest ******/
SET ANSI_NULLS ON
GO

SET QUOTED_IDENTIFIER ON
GO


/*
    File:        001_SalesJackCsvText_BTTest.sql
    Purpose:     Add optional range/package qualifiers to SalesJack filenames
                 while preserving all existing FULL_REPLACE calls.

    Deployment order:
      1. Run this script in BTTest.
      2. Run 002_SalesJackWriteCsv_BTTest.sql.
      3. Run 003_SalesJackDataExport_BTTest.sql.

    Operational assumptions:
      - C:\Scripts\SalesJack\Data exists on the SQL Server.
      - SQL Server Database Engine service account has Modify access.
      - xp_cmdshell and bcp are already approved for the Suppli pattern.
*/

CREATE OR ALTER FUNCTION [dbo].[SalesJackCsvText_Test]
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
