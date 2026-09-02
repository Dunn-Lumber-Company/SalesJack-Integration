USE [btprod]
GO

/****** Object: StoredProcedure [dbo].[1782SalesJackWriteCsv]  Environment: production ******/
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


CREATE OR ALTER PROCEDURE [dbo].[1782SalesJackWriteCsv]
    @DatasetName      sysname,
    @RunTimestamp     char(14),
    @HeaderLine       varchar(8000),
    @ExportMode       varchar(20),
    @PrimaryKeyColumns varchar(500),
    @FileQualifier     varchar(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE
        @Command         varchar(8000),
        @CommandResult   int,
        @OutputDirectory varchar(260) = 'C:\Scripts\SalesJack\Data',
        @FileBase        varchar(520),
        @FinalFile       varchar(520),
        @HeaderFile      varchar(520),
        @DataFile        varchar(520),
        @RecordCount     bigint,
        @HeaderExists    bit = 0,
        @DataExists      bit = 0,
        @FinalExists     bit = 0;

    DECLARE @CommandOutput TABLE
    (
        OutputLine nvarchar(4000) NULL
    );

    IF OBJECT_ID('tempdb..##SalesJack1782ExportLines') IS NULL
    BEGIN
        RAISERROR('##SalesJack1782ExportLines does not exist.', 16, 1);
        RETURN;
    END;

    IF @DatasetName IS NULL
       OR @DatasetName = N''
       OR PATINDEX('%[^A-Za-z0-9_]%', @DatasetName) > 0
    BEGIN
        RAISERROR('Dataset name contains unsupported characters.', 16, 1);
        RETURN;
    END;

    IF @RunTimestamp NOT LIKE REPLICATE('[0-9]', 14)
    BEGIN
        RAISERROR('Run timestamp must contain exactly 14 digits.', 16, 1);
        RETURN;
    END;

    IF @FileQualifier IS NOT NULL
       AND
       (
           @FileQualifier = ''
           OR PATINDEX('%[^A-Za-z0-9_]%', @FileQualifier) > 0
       )
    BEGIN
        RAISERROR('File qualifier contains unsupported characters.', 16, 1);
        RETURN;
    END;

    IF @HeaderLine IS NULL OR @HeaderLine = '' OR @HeaderLine LIKE '%''%'
    BEGIN
        RAISERROR('CSV header is empty or contains an unsupported apostrophe.', 16, 1);
        RETURN;
    END;

    SELECT @RecordCount = COUNT_BIG(*)
    FROM ##SalesJack1782ExportLines;

    SET @FileBase =
          @OutputDirectory + '\' + @DatasetName
        + CASE
              WHEN @FileQualifier IS NULL THEN ''
              ELSE '_' + @FileQualifier
          END
        + '_' + @RunTimestamp;
    SET @FinalFile = @FileBase + '.csv';
    SET @HeaderFile = @FileBase + '_header.tmp';
    SET @DataFile = @FileBase + '_data.tmp';

    /* Remove files only for this exact dataset and timestamp. */
    SET @Command =
          'if not exist "' + @OutputDirectory + '" exit /b 2'
        + ' & if exist "' + @HeaderFile + '" del /q "' + @HeaderFile + '"'
        + ' & if exist "' + @DataFile + '" del /q "' + @DataFile + '"'
        + ' & if exist "' + @FinalFile + '" del /q "' + @FinalFile + '"';

    EXEC master.dbo.xp_cmdshell @Command, NO_OUTPUT;

    /* Header is written separately so an empty dataset still has a valid CSV. */
    DELETE FROM @CommandOutput;
    SET @Command =
          'bcp "SELECT ''' + @HeaderLine + '''"'
        + ' queryout "' + @HeaderFile + '" -T -c -C 65001';

    INSERT INTO @CommandOutput (OutputLine)
    EXEC @CommandResult = master.dbo.xp_cmdshell @Command;

    SET @Command =
        'if exist "' + @HeaderFile + '" (echo FILE_EXISTS) else (echo FILE_MISSING)';
    DELETE FROM @CommandOutput;
    INSERT INTO @CommandOutput (OutputLine)
    EXEC master.dbo.xp_cmdshell @Command;

    IF EXISTS (SELECT 1 FROM @CommandOutput WHERE OutputLine = N'FILE_EXISTS')
    BEGIN
        SET @HeaderExists = 1;
    END;

    IF ISNULL(@CommandResult, 1) <> 0 OR @HeaderExists = 0
    BEGIN
        RAISERROR('SalesJack CSV header creation failed.', 16, 1);
        RETURN;
    END;

    /* One prebuilt CSV line per row. No field delimiter is applied by bcp. */
    DELETE FROM @CommandOutput;
    SET @Command =
          'bcp "SELECT CsvLine FROM tempdb.dbo.##SalesJack1782ExportLines ORDER BY SortOrder"'
        + ' queryout "' + @DataFile + '" -T -c -C 65001';

    INSERT INTO @CommandOutput (OutputLine)
    EXEC @CommandResult = master.dbo.xp_cmdshell @Command;

    SET @Command =
        'if exist "' + @DataFile + '" (echo FILE_EXISTS) else (echo FILE_MISSING)';
    DELETE FROM @CommandOutput;
    INSERT INTO @CommandOutput (OutputLine)
    EXEC master.dbo.xp_cmdshell @Command;

    IF EXISTS (SELECT 1 FROM @CommandOutput WHERE OutputLine = N'FILE_EXISTS')
    BEGIN
        SET @DataExists = 1;
    END;

    IF ISNULL(@CommandResult, 1) <> 0 OR @DataExists = 0
    BEGIN
        RAISERROR('SalesJack CSV data creation failed.', 16, 1);
        RETURN;
    END;

    DELETE FROM @CommandOutput;
    SET @Command =
          'copy /y /b "' + @HeaderFile + '" + "' + @DataFile + '" "' + @FinalFile + '"';

    INSERT INTO @CommandOutput (OutputLine)
    EXEC @CommandResult = master.dbo.xp_cmdshell @Command;

    SET @Command =
        'if exist "' + @FinalFile + '" (echo FILE_EXISTS) else (echo FILE_MISSING)';
    DELETE FROM @CommandOutput;
    INSERT INTO @CommandOutput (OutputLine)
    EXEC master.dbo.xp_cmdshell @Command;

    IF EXISTS (SELECT 1 FROM @CommandOutput WHERE OutputLine = N'FILE_EXISTS')
    BEGIN
        SET @FinalExists = 1;
    END;

    IF ISNULL(@CommandResult, 1) <> 0 OR @FinalExists = 0
    BEGIN
        RAISERROR('SalesJack final CSV creation failed.', 16, 1);
        RETURN;
    END;

    SET @Command = 'if exist "' + @HeaderFile + '" del /q "' + @HeaderFile + '"';
    EXEC master.dbo.xp_cmdshell @Command, NO_OUTPUT;

    SET @Command = 'if exist "' + @DataFile + '" del /q "' + @DataFile + '"';
    EXEC master.dbo.xp_cmdshell @Command, NO_OUTPUT;

    SELECT
        CAST(@DatasetName AS varchar(128)) AS DatasetName,
        @ExportMode AS ExportMode,
        @PrimaryKeyColumns AS PrimaryKeyColumns,
        @RecordCount AS RecordCount,
        @HeaderLine AS ExpectedHeader,
        @FinalFile AS OutputFile;
END;
GO

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
