# Production Nightly SalesJack Run

## Purpose

Run the approved SalesJack production export every night at 1:30 AM from `AZ-SQLW22-01`.

The job creates one isolated package under a build-wide package lock, takes a date-scoped publication lock, publishes all CSV and HASH payload files, then publishes one folder-level completion marker. After publication, the package is held locally pending SalesJack acknowledgement.

## Default Nightly Range

The default nightly range is:

- `RangeStart`: yesterday at `00:00`
- `RangeEndExclusive`: today at `00:00`
- Remote folder: `/${YYYY-MM-DD}` for the run date

Example:

A job that starts on `2026-09-09` publishes to `/2026-09-09` and includes transactional records from `2026-09-08` through `2026-09-09` exclusive.

## Package Contents

The default nightly package includes:

- 21 current FULL snapshot CSV files
- 2 InvoicePackage CSV files for the date range
- 3 OrderPackage CSV files for the modified range
- 1 SalesAnalysis3 CSV file for the date range
- 27 CSV files total
- 27 `.HASH` files
- 1 folder-level `/.status/.DONE` marker

No per-file `.DONE` files are produced.

During package creation, generated CSV files are moved into the isolated staging folder. The root `C:\Scripts\SalesJack\Data` folder should not retain loose nightly CSV copies after a successful run.

After a successful publication, the local staging folder is moved to `C:\Scripts\SalesJack\Data\PendingAck`. This keeps the working Data folder clean without starting retention before SalesJack confirms ingestion.

Move a package from `PendingAck` to `C:\Scripts\SalesJack\Data\Archive` only after SalesJack confirms successful ingestion. Until SalesJack provides a machine-readable status file, email or ticket confirmation is the acknowledgement source. Routine one-day nightly package folders in Archive are retained for 15 days by default. Manual catch-up and backfill evidence folders are archived but are not removed by the automatic retention cleanup. Failed publications leave the staging folder in place for investigation.

## Catch-Up Run

Use a manual catch-up run after the historical backfill and before enabling the schedule.

Example:

```powershell
& 'C:\Scripts\SalesJack\Invoke-SalesJackProductionNightlyRun.ps1' -RangeStart ([datetime]'2026-09-01') -RangeEndExclusive ([datetime]'2026-09-08') -RemoteDate ([datetime]'2026-09-08')
```

This publishes one catch-up folder for the full missing range.

## SQL Agent Deployment

Run these scripts in `msdb` on `AZ-SQLW22-01`:

1. `017_Create_1782SalesJack_Production_Nightly_Job.sql`
2. `018_Verify_1782SalesJack_Production_Nightly_Job.sql`

The create script leaves the job disabled. The verification script requires exactly one attached schedule and confirms it is enabled, daily, starts at 1:30 AM, and runs once per day.

Enable the job only after the catch-up package is accepted by SalesJack:

```sql
:r .\019_Enable_1782SalesJack_Production_Nightly_Job.sql
```

## Archive Retention

The nightly runner accepts these optional parameters:

- `PendingAckFolder`: defaults to `C:\Scripts\SalesJack\Data\PendingAck`
- `ArchiveFolder`: defaults to `C:\Scripts\SalesJack\Data\Archive`
- `ArchiveRetentionDays`: defaults to `15`

Only acknowledged archived one-day nightly folders are removed by retention cleanup. A folder must be in `Archive`, match `ProductionPackage_Daily_YYYYMMDD_YYYYMMDD_*`, and have an end date exactly one day after the start date.

Packages in `PendingAck` are never removed by retention cleanup. Manual catch-up folders, multi-day daily folders, and backfill evidence folders are not automatically deleted. Retire those folders manually only after SalesJack validation and internal audit needs are complete.

## Operating Rule

Do not publish two packages to the same remote dated folder. The package builder serializes access to the shared Data folder during package discovery. The nightly runner serializes publication by remote date using a local lock file. The publisher also refuses to publish if payload files, `.part` files, or `/.status/.DONE` already exist.

## Manual Acknowledgement Archive

Until SalesJack provides `.ack` or `.error` files, archive confirmed packages manually after email or ticket confirmation.

```powershell
& 'C:\Scripts\SalesJack\Move-SalesJackAcknowledgedPackage.ps1' `
    -PackageName 'ProductionPackage_Daily_YYYYMMDD_YYYYMMDD_YYYYMMDDTHHMMSSZ' `
    -SalesJackConfirmed
```

The script refuses to archive unless `-SalesJackConfirmed` is supplied. It also validates that the pending package contains CSV files and the matching number of HASH files.
