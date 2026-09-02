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

/*
    File:        016_Drop_1782SalesJack_Production_Smoke_Job.sql
    Purpose:     Remove only the temporary production SQL Agent smoke-test job.
*/

DECLARE @JobName sysname = N'1782 SalesJack Production Job Smoke Test';

IF EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
)
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_name = @JobName,
        @delete_unused_schedule = 0;

    PRINT 'Removed the 1782 SalesJack production smoke-test job.';
END
ELSE
BEGIN
    PRINT 'The 1782 SalesJack production smoke-test job does not exist. No change made.';
END;
GO

SET NOEXEC OFF;
GO
