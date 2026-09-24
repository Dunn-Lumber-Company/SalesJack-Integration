# Production Nightly SalesJack Run

## Purpose

Run the approved SalesJack production export every night at 1:30 AM from `AZ-SQLW22-01`.

The job creates one isolated package under a build-wide package lock, takes a date-scoped publication lock, publishes all CSV and HASH payload files, then publishes one folder-level completion marker. After successful publication, the package is archived locally for resend or audit.

## Default Nightly Range

The default nightly range is:

- `RangeStart`: yesterday at `00:00`
- `RangeEndExclusive`: today at `00:00`
- Remote folder: `/${YYYY-MM-DD}` for the run date

Example:

A job that starts on `2026-09-09` publishes to `/2026-09-09` and includes transactional records from `2026-09-08` through `2026-09-09` exclusive.

## Package Contents

The default nightly package includes:

- 22 current FULL snapshot CSV files, including OrderHeader
- 2 InvoicePackage CSV files for the date range
- 2 OrderPackage child CSV files for the modified range
- 1 SalesAnalysis3 CSV file for the date range
- 27 CSV files total
- 27 `.HASH` files
- 1 folder-level `/.status/.DONE` marker

No per-file `.DONE` files are produced.

OrderHeader is included in the FULL snapshot set because BisTrack can change `OrderHeader.InvoiceID` without changing `OrderHeader.DateTimeLastModified`. In the default nightly package, OrderLine and OrderLinePriceInfo remain selected from parent `OrderHeader.DateTimeLastModified`.

When `-ExcludeFullSnapshot` is used, the order package includes a range-scoped `OrderHeader` manifest plus OrderLine and OrderLinePriceInfo. The manifest carries selected parent OrderIDs so SalesJack can clear stale child rows for orders that now have no remaining lines.


During package creation, generated CSV files are moved into the isolated staging folder. The root `C:\Scripts\SalesJack\Data` folder should not retain loose nightly CSV copies after a successful run.

After a successful publication, the local staging folder is moved to `C:\Scripts\SalesJack\Data\Archive`. This keeps the working Data folder clean and retains the exact CSV/HASH payloads for resend or audit. Routine one-day nightly package folders in Archive are retained for 15 days by default. Manual catch-up and backfill evidence folders are archived but are not removed by the automatic retention cleanup. Failed publications leave the staging folder in place for investigation.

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

- `ArchiveFolder`: defaults to `C:\Scripts\SalesJack\Data\Archive`
- `ArchiveRetentionDays`: defaults to `15`

Only archived one-day nightly folders are removed by retention cleanup. A folder must be in `Archive`, match `ProductionPackage_Daily_YYYYMMDD_YYYYMMDD_*`, and have an end date exactly one day after the start date.

Manual catch-up folders, multi-day daily folders, and backfill evidence folders are not automatically deleted. Retire those folders manually only after SalesJack validation and internal audit needs are complete.

## Operating Rule

Do not publish two packages to the same remote dated folder. The package builder serializes access to the shared Data folder during package discovery. The nightly runner serializes publication by remote date using a local lock file. The publisher also refuses to publish if payload files, `.part` files, or `/.status/.DONE` already exist.

