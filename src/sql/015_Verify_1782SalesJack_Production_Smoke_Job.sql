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
    File:        015_Verify_1782SalesJack_Production_Smoke_Job.sql
    Purpose:     Read-only verification of the disabled, unscheduled Job-only
                 production SQL Agent smoke-test job.
*/

DECLARE @JobName sysname = N'1782 SalesJack Production Job Smoke Test';
DECLARE @ExpectedCommand nvarchar(max) =
    N'"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Scripts\SalesJack\SalesJackDataExport-Production.ps1" -ExportData Job';

IF NOT EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
      AND enabled = 0
      AND SUSER_SNAME(owner_sid) = N'sa'
)
BEGIN
    THROW 51030, 'The production smoke-test job is missing, enabled, or has the wrong owner.', 1;
END;

IF
(
    SELECT COUNT_BIG(*)
    FROM msdb.dbo.sysjobsteps AS stepInfo
    INNER JOIN msdb.dbo.sysjobs AS jobInfo
        ON jobInfo.job_id = stepInfo.job_id
    WHERE jobInfo.name = @JobName
      AND stepInfo.step_id = 1
      AND stepInfo.subsystem = N'CmdExec'
      AND stepInfo.command = @ExpectedCommand
      AND stepInfo.retry_attempts = 0
) <> 1
BEGIN
    THROW 51031, 'The production smoke-test job step does not match the approved Job-only command.', 1;
END;

IF EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs AS jobInfo
    INNER JOIN msdb.dbo.sysjobschedules AS jobSchedule
        ON jobSchedule.job_id = jobInfo.job_id
    WHERE jobInfo.name = @JobName
)
BEGIN
    THROW 51032, 'The production smoke-test job must not have a schedule.', 1;
END;

IF
(
    SELECT COUNT_BIG(*)
    FROM msdb.dbo.sysjobsteps AS stepInfo
    INNER JOIN msdb.dbo.sysjobs AS jobInfo
        ON jobInfo.job_id = stepInfo.job_id
    WHERE jobInfo.name = @JobName
) <> 1
BEGIN
    THROW 51033, 'The production smoke-test job must contain exactly one step.', 1;
END;

SELECT
    @@SERVERNAME AS CurrentServer,
    DB_NAME() AS CurrentDatabase,
    jobInfo.name AS JobName,
    jobInfo.enabled AS Enabled,
    SUSER_SNAME(jobInfo.owner_sid) AS OwnerName,
    stepInfo.step_id AS StepID,
    stepInfo.step_name AS StepName,
    stepInfo.subsystem AS Subsystem,
    stepInfo.command AS Command,
    stepInfo.retry_attempts AS RetryAttempts,
    COUNT(jobSchedule.schedule_id) AS ScheduleCount
FROM msdb.dbo.sysjobs AS jobInfo
INNER JOIN msdb.dbo.sysjobsteps AS stepInfo
    ON stepInfo.job_id = jobInfo.job_id
LEFT JOIN msdb.dbo.sysjobschedules AS jobSchedule
    ON jobSchedule.job_id = jobInfo.job_id
WHERE jobInfo.name = @JobName
GROUP BY
    jobInfo.name,
    jobInfo.enabled,
    jobInfo.owner_sid,
    stepInfo.step_id,
    stepInfo.step_name,
    stepInfo.subsystem,
    stepInfo.command,
    stepInfo.retry_attempts;

PRINT '1782 SALESJACK PRODUCTION SMOKE-TEST JOB VERIFICATION: PASSED';
GO

SET NOEXEC OFF;
GO
