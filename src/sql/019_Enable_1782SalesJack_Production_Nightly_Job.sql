USE [msdb];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF UPPER(CONVERT(sysname, SERVERPROPERTY('ServerName'))) <> N'AZ-SQLW22-01'
   OR DB_NAME() <> N'msdb'
BEGIN
    RAISERROR('This script may run only against msdb on AZ-SQLW22-01.', 16, 1);
    SET NOEXEC ON;
END;
GO

DECLARE @JobName sysname = N'1782 SalesJack Production Nightly Export';

IF NOT EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
      AND enabled = 0
)
BEGIN
    THROW 51060, 'The production nightly job is missing or is not in the expected disabled state.', 1;
END;

EXEC msdb.dbo.sp_update_job
    @job_name = @JobName,
    @enabled = 1;

PRINT '1782 SALESJACK PRODUCTION NIGHTLY JOB ENABLE: PASSED';
GO

SET NOEXEC OFF;
GO
