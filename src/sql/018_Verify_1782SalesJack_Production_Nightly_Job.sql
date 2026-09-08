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
DECLARE @ExpectedCommand nvarchar(max) =
    N'"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Scripts\SalesJack\Invoke-SalesJackProductionNightlyRun.ps1"';

IF NOT EXISTS
(
    SELECT 1
    FROM msdb.dbo.sysjobs
    WHERE name = @JobName
      AND enabled = 0
      AND SUSER_SNAME(owner_sid) = N'sa'
)
BEGIN
    THROW 51050, 'The production nightly job is missing, enabled, or has the wrong owner.', 1;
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
      AND stepInfo.proxy_id IS NULL
      AND stepInfo.command = @ExpectedCommand
      AND stepInfo.on_success_action = 1
      AND stepInfo.on_success_step_id = 0
      AND stepInfo.on_fail_action = 2
      AND stepInfo.on_fail_step_id = 0
      AND stepInfo.retry_attempts = 0
) <> 1
BEGIN
    THROW 51051, 'The production nightly job step does not match the approved command.', 1;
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
    THROW 51052, 'The production nightly job must contain exactly one step.', 1;
END;

IF
(
    SELECT COUNT_BIG(*)
    FROM msdb.dbo.sysjobservers AS jobServer
    INNER JOIN msdb.dbo.sysjobs AS jobInfo
        ON jobInfo.job_id = jobServer.job_id
    WHERE jobInfo.name = @JobName
      AND jobServer.server_id = 0
) <> 1
OR
(
    SELECT COUNT_BIG(*)
    FROM msdb.dbo.sysjobservers AS jobServer
    INNER JOIN msdb.dbo.sysjobs AS jobInfo
        ON jobInfo.job_id = jobServer.job_id
    WHERE jobInfo.name = @JobName
) <> 1
BEGIN
    THROW 51053, 'The production nightly job must target exactly the local SQL Server.', 1;
END;

IF
(
    SELECT COUNT_BIG(*)
    FROM msdb.dbo.sysjobs AS jobInfo
    INNER JOIN msdb.dbo.sysjobschedules AS jobSchedule
        ON jobSchedule.job_id = jobInfo.job_id
    WHERE jobInfo.name = @JobName
) <> 1
BEGIN
    THROW 51054, 'The production nightly job must have exactly one attached schedule.', 1;
END;

IF
(
    SELECT COUNT_BIG(*)
    FROM msdb.dbo.sysjobs AS jobInfo
    INNER JOIN msdb.dbo.sysjobschedules AS jobSchedule
        ON jobSchedule.job_id = jobInfo.job_id
    INNER JOIN msdb.dbo.sysschedules AS scheduleInfo
        ON scheduleInfo.schedule_id = jobSchedule.schedule_id
    WHERE jobInfo.name = @JobName
      AND scheduleInfo.enabled = 1
      AND scheduleInfo.freq_type = 4
      AND scheduleInfo.freq_interval = 1
      AND scheduleInfo.freq_subday_type = 1
      AND scheduleInfo.freq_subday_interval = 0
      AND scheduleInfo.active_start_time = 013000
) <> 1
BEGIN
    THROW 51055, 'The production nightly job must have one enabled daily schedule that runs once at 1:30 AM.', 1;
END;

SELECT
    @@SERVERNAME AS CurrentServer,
    DB_NAME() AS CurrentDatabase,
    jobInfo.name AS JobName,
    jobInfo.enabled AS JobEnabled,
    SUSER_SNAME(jobInfo.owner_sid) AS OwnerName,
    stepInfo.step_id AS StepID,
    stepInfo.step_name AS StepName,
    stepInfo.subsystem AS Subsystem,
    ISNULL(stepInfo.proxy_id, 0) AS ProxyID,
    stepInfo.command AS Command,
    stepInfo.on_success_action AS OnSuccessAction,
    stepInfo.on_success_step_id AS OnSuccessStepID,
    stepInfo.on_fail_action AS OnFailAction,
    stepInfo.on_fail_step_id AS OnFailStepID,
    stepInfo.retry_attempts AS RetryAttempts,
    jobServer.server_id AS TargetServerID,
    scheduleInfo.name AS ScheduleName,
    COUNT(*) OVER (PARTITION BY jobInfo.job_id) AS AttachedScheduleCount,
    scheduleInfo.enabled AS ScheduleEnabled,
    scheduleInfo.freq_type AS FrequencyType,
    scheduleInfo.freq_interval AS FrequencyInterval,
    scheduleInfo.freq_subday_type AS SubdayType,
    scheduleInfo.freq_subday_interval AS SubdayInterval,
    scheduleInfo.active_start_time AS ActiveStartTime
FROM msdb.dbo.sysjobs AS jobInfo
INNER JOIN msdb.dbo.sysjobsteps AS stepInfo
    ON stepInfo.job_id = jobInfo.job_id
INNER JOIN msdb.dbo.sysjobservers AS jobServer
    ON jobServer.job_id = jobInfo.job_id
INNER JOIN msdb.dbo.sysjobschedules AS jobSchedule
    ON jobSchedule.job_id = jobInfo.job_id
INNER JOIN msdb.dbo.sysschedules AS scheduleInfo
    ON scheduleInfo.schedule_id = jobSchedule.schedule_id
WHERE jobInfo.name = @JobName;

PRINT '1782 SALESJACK PRODUCTION NIGHTLY JOB VERIFICATION: PASSED';
GO

SET NOEXEC OFF;
GO
