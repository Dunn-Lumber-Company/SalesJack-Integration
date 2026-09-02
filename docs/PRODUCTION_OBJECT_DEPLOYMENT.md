# Production SQL Object Deployment

## Scope

This release prepares the production SQL objects required by the SalesJack
export. It does not execute an export, create a SQL Agent job, upload files, or
publish a completion marker.

Production database:

- Server: `AZ-SQLW22-01`
- Database: `btprod`

Production objects:

- `dbo.1782SalesJackCsvText`
- `dbo.1782SalesJackWriteCsv`
- `dbo.1782SalesJackDataExport`
- `dbo.1782IX_OrderHeader_DateTimeLastModified`

The index is a separate controlled change and is not required for initial
module creation.

## Preconditions

Confirm the SSMS connection before executing any script:

```sql
SELECT
    @@SERVERNAME AS CurrentServer,
    DB_NAME() AS CurrentDatabase;
```

Expected values:

- Server: `AZ-SQLW22-01`
- Database: `btprod`

Confirm whether any prefixed objects already exist:

```sql
USE [btprod];
GO

SELECT
    schemaInfo.name AS SchemaName,
    objectInfo.name AS ObjectName,
    objectInfo.type_desc AS ObjectType,
    objectInfo.create_date AS CreateDate,
    objectInfo.modify_date AS ModifyDate
FROM sys.objects AS objectInfo
INNER JOIN sys.schemas AS schemaInfo
    ON schemaInfo.schema_id = objectInfo.schema_id
WHERE objectInfo.name LIKE N'1782SalesJack%'
ORDER BY objectInfo.name;

SELECT
    schemaInfo.name AS SchemaName,
    tableInfo.name AS TableName,
    indexInfo.name AS IndexName,
    indexInfo.type_desc AS IndexType,
    indexInfo.is_disabled AS IsDisabled
FROM sys.indexes AS indexInfo
INNER JOIN sys.tables AS tableInfo
    ON tableInfo.object_id = indexInfo.object_id
INNER JOIN sys.schemas AS schemaInfo
    ON schemaInfo.schema_id = tableInfo.schema_id
WHERE tableInfo.object_id = OBJECT_ID(N'dbo.OrderHeader')
  AND indexInfo.name = N'1782IX_OrderHeader_DateTimeLastModified';
```

Stop if an existing object was not created through this repository. Preserve
its definition and obtain DBA approval before replacement.

Confirm the SQL Database Engine service account and SQL Agent service account:

```sql
SELECT
    servicename,
    service_account,
    status_desc,
    startup_type_desc
FROM sys.dm_server_services
ORDER BY servicename;
```

The Database Engine account requires Modify access to
`C:\Scripts\SalesJack\Data`. The future SQL Agent account requires the
runtime permissions documented in the main README.

## Module deployment

Each production SQL file checks the full SQL Server instance identity through
`SERVERPROPERTY('ServerName')` and validates the active database. The guard
activates `SET NOEXEC ON` when the target is not `AZ-SQLW22-01 / btprod`. This prevents
later `GO` batches from executing. Each file restores `SET NOEXEC OFF` at
the end.

Open and execute each complete file in one SSMS query window. Do not select and
run individual batches because that can bypass the guard.

Run these scripts in order:

1. `008_Create_1782SalesJackCsvText_Production.sql`
2. `009_Create_1782SalesJackWriteCsv_Production.sql`
3. `010_Create_1782SalesJackDataExport_Production.sql`
4. `011_Verify_1782SalesJack_Production.sql`

The first three scripts use `CREATE OR ALTER`. They create only SQL modules.
They do not execute the export procedure.

The verification script must return:

- `dbo.1782SalesJackCsvText` as a scalar SQL function
- `dbo.1782SalesJackWriteCsv` as a SQL stored procedure
- `dbo.1782SalesJackDataExport` as a SQL stored procedure
- `1782 SALESJACK PRODUCTION OBJECT VERIFICATION: PASSED`

## OrderHeader index

Do not run
`012_Create_1782SalesJack_OrderHeader_Index_Production.sql` with the module
deployment.

Before index creation:

1. Confirm the production maintenance window.
2. Confirm data-file and transaction-log free space.
3. Capture active blocking and long-running transactions.
4. Confirm the existing index list for `dbo.OrderHeader`.
5. Have the DBA monitor the online build.

The script uses an online build, `MAXDOP = 2`, and low-priority lock waiting.
It aborts its own wait rather than terminating a blocking production session.

## Rollback

Disable any SalesJack SQL Agent jobs and confirm no export is active.

Run:

- `013_Rollback_1782SalesJack_Production.sql`

The rollback removes only the three prefixed SalesJack modules and the
SalesJack-specific OrderHeader index.

## Release gate

Production object creation does not authorize backfill execution.

Backfill requires:

- environment-neutral PowerShell configuration
- production range and row-count discovery
- storage and runtime estimates
- monthly transactional chunking
- full-package reconciliation
- approved SFTP publication date
- one folder-level `.status/.DONE` marker published last
