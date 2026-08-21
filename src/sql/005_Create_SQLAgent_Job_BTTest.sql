USE [msdb];
GO

/*
    File:        005_Create_SQLAgent_Job_BTTest.sql
    Purpose:     Recreate the manual BTTest FULL_REPLACE export validation job.
    Environment: BTTest only. No schedule. No SFTP.
*/

DECLARE @JobName sysname = N'SalesJack Data Export - BTTest Manual';
DECLARE @JobId uniqueidentifier;
DECLARE @ReturnCode int;

IF EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
)
BEGIN
    EXEC msdb.dbo.sp_delete_job
        @job_name = @JobName,
        @delete_unused_schedule = 1;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_job
    @job_name = @JobName,
    @enabled = 1,
    @notify_level_eventlog = 2,
    @description = N'Manual BTTest validation of all SalesJack FULL_REPLACE datasets. No schedule and no SFTP.',
    @category_name = N'[Uncategorized (Local)]',
    @owner_login_name = N'sa',
    @job_id = @JobId OUTPUT;

IF @ReturnCode <> 0
BEGIN
    RAISERROR('Failed to create the SalesJack BTTest manual export job.', 16, 1);
    RETURN;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_jobstep
    @job_id = @JobId,
    @step_name = N'Export, validate, and archive FULL_REPLACE datasets',
    @step_id = 1,
    @subsystem = N'CmdExec',
    @command = N'"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Scripts\SalesJack\SalesJackDataExport.ps1" -ExportData ALL -ArchiveAfterValidation',
    @cmdexec_success_code = 0,
    @on_success_action = 1,
    @on_fail_action = 2,
    @retry_attempts = 0,
    @retry_interval = 0;

IF @ReturnCode <> 0
BEGIN
    RAISERROR('Failed to create the SalesJack BTTest manual export job step.', 16, 1);
    RETURN;
END;

EXEC @ReturnCode = msdb.dbo.sp_add_jobserver
    @job_id = @JobId,
    @server_name = N'(local)';

IF @ReturnCode <> 0
BEGIN
    RAISERROR('Failed to assign the SalesJack BTTest manual export job to the local server.', 16, 1);
    RETURN;
END;
GO
