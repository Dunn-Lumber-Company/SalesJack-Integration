# Production SQL Agent Smoke Test

## Scope

This release creates one disabled and unscheduled SQL Agent job:

`1782 SalesJack Production Job Smoke Test`

The job runs the production PowerShell runner with `-ExportData Job`. The
runner itself rejects every other dataset, SFTP publication, and archiving.

## Deployment

Run complete files in SSMS while connected to `AZ-SQLW22-01`:

1. `014_Create_1782SalesJack_Production_Smoke_Job.sql`
2. `015_Verify_1782SalesJack_Production_Smoke_Job.sql`

Do not run selected batches. Do not enable the job or add a schedule.

Verification must report:

- database `msdb`
- job enabled value `0`
- owner `sa`
- one CmdExec step
- proxy ID `0`, which uses the SQL Agent service identity
- command ending in `-ExportData Job`
- retry attempts `0`
- success action `1` and failure action `2`, both terminal actions
- target server ID `0`, representing the local SQL Server
- schedule count `0`

## Execution

Capture the current newest Job CSV and production log timestamps. Then start the
job manually once.

Monitor it until it reaches a terminal state. A successful run must create and
validate exactly one new `Job_*.csv` through the production runner. It must not
create HASH files, archives, or a completion marker.

The SQL Agent execution identity is `DLC\awsql2201agent`.

## Rollback

Run `016_Drop_1782SalesJack_Production_Smoke_Job.sql` to remove only the
temporary smoke-test job. The rollback removes job-to-schedule associations but
does not delete schedule objects.

This job does not authorize a schedule, a full export, or SFTP publication.
