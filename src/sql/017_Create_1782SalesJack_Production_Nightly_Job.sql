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
    File:        017_Create_1782SalesJack_Production_Nightly_Job.sql
    Purpose:     Create a disabled SQL Agent job scheduled daily at 1:30 AM.
                 The job publishes the prior day's production SalesJack package.
*/

DECLARE @JobName sysname = N'1782 SalesJack Production Nightly Export';
DECLARE @ScheduleName sysname = N'1782 SalesJack Production Nightly Export - 1:30 AM';
DECLARE @JobId uniqueidentifier;
DECLARE @ReturnCode int;

IF EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
)
BEGIN
    THROW 51040, 'The production SalesJack nightly job already exists. No change made.', 1;
END;

IF EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysschedules
    WHERE name = @ScheduleName
)
BEGIN
    THROW 51046, 'The production SalesJack nightly schedule already exists without the expected job. No change made.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_job
    @job_name = @JobName,
    @enabled = 0,
    @notify_level_eventlog = 2,
    @description = N'Disabled on creation. Publishes the daily production SalesJack package after final approval.',
    @category_name = N'[Uncategorized (Local)]',
    @owner_login_name = N'sa',
    @job_id = @JobId OUTPUT;

IF @ReturnCode <> 0
BEGIN
    THROW 51041, 'Failed to create the production SalesJack nightly job.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_jobstep
    @job_id = @JobId,
    @step_name = N'Create and publish daily SalesJack package',
    @step_id = 1,
    @subsystem = N'CmdExec',
    @command = N'"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Scripts\SalesJack\Invoke-SalesJackProductionNightlyRun.ps1"',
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

    THROW 51042, 'Failed to create the production SalesJack nightly job step. The partial job was removed.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_schedule
    @schedule_name = @ScheduleName,
    @enabled = 1,
    @freq_type = 4,
    @freq_interval = 1,
    @freq_subday_type = 1,
    @freq_subday_interval = 0,
    @active_start_time = 013000;

IF @ReturnCode <> 0
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_id = @JobId,
        @delete_unused_schedule = 0;

    THROW 51043, 'Failed to create the production SalesJack nightly schedule. The partial job was removed.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_attach_schedule
    @job_id = @JobId,
    @schedule_name = @ScheduleName;

IF @ReturnCode <> 0
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_id = @JobId,
        @delete_unused_schedule = 0;

    EXEC msdb.dbo.sp_delete_schedule
        @schedule_name = @ScheduleName,
        @force_delete = 1;

    THROW 51044, 'Failed to attach the production SalesJack nightly schedule. The partial job and schedule were removed.', 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_jobserver
    @job_id = @JobId,
    @server_name = N'(local)';

IF @ReturnCode <> 0
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_id = @JobId,
        @delete_unused_schedule = 0;

    EXEC msdb.dbo.sp_delete_schedule
        @schedule_name = @ScheduleName,
        @force_delete = 1;

    THROW 51045, 'Failed to assign the production SalesJack nightly job. The partial job and schedule were removed.', 1;
END;

PRINT '1782 SALESJACK PRODUCTION NIGHTLY JOB CREATION: PASSED';
GO

SET NOEXEC OFF;
GO
