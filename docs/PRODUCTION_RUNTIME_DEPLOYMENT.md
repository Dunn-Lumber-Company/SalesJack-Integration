# Production PowerShell Runtime Deployment

## Scope

This release adds the production-only SalesJack Job smoke-test runner. It
creates and validates one local CSV. Production archiving and SFTP publication
remain blocked.

Target:

- Server: `AZ-SQLW22-01`
- Database: `btprod`
- Procedure: `dbo.1782SalesJackDataExport`
- Runtime: `C:\Scripts\SalesJack\SalesJackDataExport-Production.ps1`

This release does not create an index, SQL Agent job, schedule, HASH file,
completion marker, or SFTP payload.

## Controls

The runner:

- refuses to execute unless `[Environment]::MachineName` is `AZ-SQLW22-01`
- uses the fixed production SQL Server FQDN
- uses only `btprod`
- calls only `dbo.1782SalesJackDataExport`
- accepts only `-ExportData Job`
- derives the computer identity from `[Environment]::MachineName`
- blocks `-EnableSftp` before SQL execution
- blocks `-ArchiveAfterValidation` before SQL execution
- derives execution time internally and does not accept a date override
- uses a production-specific lock and log name
- retains the existing CSV, row-count, key, and package relationship validation

## Deployment

Pull the merged release on the administrative workstation:

```powershell
Set-Location 'C:\Source\SalesJack-Integration'

git switch main
git pull --ff-only
```

Copy this file to the production runtime using the approved administrative file
transfer path:

```text
src\powershell\SalesJackDataExport-Production.ps1
```

Target:

```text
C:\Scripts\SalesJack\SalesJackDataExport-Production.ps1
```

Compare SHA-256 hashes for the repository file and deployed copy. They must
match. Unblock the deployed file before execution.

## Local-only smoke test

Run directly on `AZ-SQLW22-01`:

```powershell
$scriptPath = 'C:\Scripts\SalesJack\SalesJackDataExport-Production.ps1'
$dataFolder = 'C:\Scripts\SalesJack\Data'
$testStart = Get-Date

Unblock-File -LiteralPath $scriptPath

& $scriptPath -ExportData Job

if ($LASTEXITCODE -ne 0) {
    throw "Production Job smoke test failed with exit code $LASTEXITCODE."
}

$jobFiles = @(
    Get-ChildItem -LiteralPath $dataFolder -Filter 'Job_*.csv' -File |
        Where-Object LastWriteTime -ge $testStart.AddSeconds(-2)
)

if ($jobFiles.Count -ne 1) {
    throw "Expected one new Job CSV but found $($jobFiles.Count)."
}

$jobFile = $jobFiles[0]
$header = Get-Content -LiteralPath $jobFile.FullName -TotalCount 1

if ($header -ne 'JobID,JobReference,Deleted') {
    throw "Unexpected Job header: $header"
}

[pscustomobject]@{
    FileName = $jobFile.Name
    Length = $jobFile.Length
    Header = $header
    LastWriteTime = $jobFile.LastWriteTime
}

Write-Host 'SALESJACK PRODUCTION LOCAL SMOKE TEST: PASSED' -ForegroundColor Green
```

Expected behavior:

- the log identifies `AZ-SQLW22-01.dlc.dunnlumber.com/btprod`
- the log identifies `dbo.1782SalesJackDataExport`
- exactly one Job CSV is created and validated
- the CSV remains in the Data directory
- no HASH file is created
- no archive is created
- no remote connection occurs
- no `.DONE` marker is created

Retain the Job CSV and production log until the result is recorded in GitHub.

## Stop conditions

Stop if:

- the runner reports any computer or SQL server other than `AZ-SQLW22-01`
- the runner reports any database other than `btprod`
- the procedure name is not `dbo.1782SalesJackDataExport`
- SQL and CSV row counts differ
- the header differs from `JobID,JobReference,Deleted`
- any SFTP session is attempted
- more than one new Job file is created

## Next gate

A passed local Job test authorizes work on:

1. A disabled, manual SQL Agent smoke-test job.
2. Execution under `DLC\awsql2201agent`.
3. Production range discovery and backfill sizing.
4. Separate review of the OrderHeader index.
5. Backfill staging and reconciliation.

It does not authorize SFTP publication or creation of the folder-level
`.status/.DONE` marker.
