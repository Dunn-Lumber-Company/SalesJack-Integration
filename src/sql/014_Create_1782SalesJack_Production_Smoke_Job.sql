USE [msdb];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

/*
    SET NOEXEC remains active across GO batches. If the production SQL Server
    instance check fails, later batches are compiled but not executed.
*/
IF UPPER(CONVERT(sysname, SERVERPROPERTY('ServerName'))) <> N'AZ-SQLW22-01'
   OR DB_NAME() <> N'msdb'
BEGIN
    RAISERROR('This script may run only against msdb on AZ-SQLW22-01.', 16, 1);
    SET NOEXEC ON;
END;
GO

/*
    File:        014_Create_1782SalesJack_Production_Smoke_Job.sql
    Purpose:     Create a disabled, unscheduled SQL Agent job for the Job-only
                 local production smoke test.
    Environment: AZ-SQLW22-01 only.
*/

DECLARE @JobName sysname = N'1782 SalesJack Production Job Smoke Test';
DECLARE @JobId uniqueidentifier;
DECLARE @ReturnCode int;

IF EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
)
BEGIN
    THROW 51020, 'The production SalesJack smoke-test job already exists. No change made.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_job
    @job_name = @JobName,
    @enabled = 0,
    @notify_level_eventlog = 2,
    @description = N'Disabled and unscheduled. Runs only the local Job CSV smoke test. No archive and no SFTP.',
    @category_name = N'[Uncategorized (Local)]',
    @owner_login_name = N'sa',
    @job_id = @JobId OUTPUT;

IF @ReturnCode <> 0
BEGIN
    THROW 51021, 'Failed to create the production SalesJack smoke-test job.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_jobstep
    @job_id = @JobId,
    @step_name = N'Create and validate local Job CSV',
    @step_id = 1,
    @subsystem = N'CmdExec',
    @proxy_id = 0,
    @command = N'"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Scripts\SalesJack\SalesJackDataExport-Production.ps1" -ExportData Job',
    @cmdexec_success_code = 0,
    @on_success_action = 1,
    @on_fail_action = 2,
    @retry_attempts = 0,
    @retry_interval = 0;

IF @ReturnCode <> 0
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_id = @JobId,
        @delete_unused_schedule = 0;

    THROW 51022, 'Failed to create the production SalesJack smoke-test job step. The partial job was removed.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_jobserver
    @job_id = @JobId,
    @server_name = N'(local)';

IF @ReturnCode <> 0
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_id = @JobId,
        @delete_unused_schedule = 0;

    THROW 51023, 'Failed to assign the production SalesJack smoke-test job. The partial job was removed.', 1;
END;

PRINT '1782 SALESJACK PRODUCTION SMOKE-TEST JOB CREATION: PASSED';
GO

/* Restore normal execution for the current SSMS session. */
SET NOEXEC OFF;
GO
