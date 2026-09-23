# SalesJack Integration

Nightly export of approved Epicor BisTrack data from Dunn Lumber to SalesJack through Azure Blob Storage SFTP.

The integration extracts CSV files on the SQL Server, validates them in PowerShell, publishes completed files to a dated SFTP directory, and retains local package evidence for resend or audit.

## Current status

**Production SQL objects, PowerShell runtime, historical backfill, catch-up publication, and the folder-level completion protocol are proven. The production nightly SQL Agent job is configured for the approved 1:30 AM schedule.**

Validated as of September 2026:

- 27 approved datasets are represented across full replacements and transactional packages.
- Primary keys were validated against BTTest.
- Header-only empty datasets are supported.
- Invoice and order parent-child relationships are validated before release.
- SalesAnalysis3 exact duplicate rows are intentionally preserved.
- PowerShell execution succeeds interactively and under the SQL Server Agent service account.
- Outbound TCP 22, DNS resolution, and strict Azure SFTP host-key validation succeed.
- RSA-4096 private-key authentication succeeds.
- A controlled 33-dataset schema-review package was uploaded with 33 SHA-256 hash files.
- Seven-file schema validation package was ingested and accepted by SalesJack.
- Three annual production backfill packages were delivered and processed by SalesJack.
- Production catch-up package `/2026-09-08` was delivered with 27 CSV files, 27 HASH files, and one folder-level marker.
- Nightly completion is signaled by one zero-byte `/YYYY-MM-DD/.status/.DONE` marker.
- Generated CSVs are moved into isolated package folders. The root `Data` folder should not retain loose nightly CSV copies.
- Published packages are moved to `Data\Archive` after successful SFTP publication.

## Architecture

```mermaid
flowchart TD
    A["BisTrack SQL Server"] --> B["SQL export procedures"]
    B --> C["UTF-8 CSV files"]
    C --> D["PowerShell validation"]
    D --> E["Azure SFTP daily folder"]
    E --> F["SalesJack ingestion and status"]
```

SQL performs extraction and CSV generation. PowerShell owns orchestration, validation, SFTP publication, logging, locking, local archive evidence, and retention.

## Environments

| Environment | SQL Server | Database | SQL objects | Status |
|---|---|---|---|---|
| Test | `AZ-SQLW22-02` | `BTTest` | `dbo.SalesJackCsvText_Test`, `dbo.SalesJackWriteCsv_Test`, `dbo.SalesJackDataExport_Test` | Export and validation tested |
| Production | `AZ-SQLW22-01` | `btprod` | `dbo.1782SalesJackCsvText`, `dbo.1782SalesJackWriteCsv`, `dbo.1782SalesJackDataExport` | Deployed, smoke tested, backfill delivered, nightly job configured |

BTTest and production use separate PowerShell entry points and separate SQL object names.

## Repository layout

```text
src/
  powershell/
    SalesJackDataExport.ps1
    SalesJackDataExport-Production.ps1
    New-SalesJackSchemaTestPackage.ps1
    New-SalesJackProductionPackage.ps1
    Invoke-SalesJackProductionNightlyRun.ps1
    Publish-SalesJackPackage.ps1
  sql/
    001_SalesJackCsvText_BTTest.sql
    002_SalesJackWriteCsv_BTTest.sql
    003_SalesJackDataExport_BTTest.sql
    004_Create_OrderHeader_Export_Index_BTTest.sql
    005_Create_SQLAgent_Job_BTTest.sql
    006_Create_InvoicePackage_Job_BTTest.sql
    007_Verify_Requested_Columns_BTTest.sql
    008_Create_1782SalesJackCsvText_Production.sql
    009_Create_1782SalesJackWriteCsv_Production.sql
    010_Create_1782SalesJackDataExport_Production.sql
    011_Verify_1782SalesJack_Production.sql
    012_Create_1782SalesJack_OrderHeader_Index_Production.sql
    013_Rollback_1782SalesJack_Production.sql
    014_Create_1782SalesJack_Production_Smoke_Job.sql
    015_Verify_1782SalesJack_Production_Smoke_Job.sql
    016_Drop_1782SalesJack_Production_Smoke_Job.sql
    017_Create_1782SalesJack_Production_Nightly_Job.sql
    018_Verify_1782SalesJack_Production_Nightly_Job.sql
    019_Enable_1782SalesJack_Production_Nightly_Job.sql
config/
deploy/
docs/
  PRODUCTION_OBJECT_DEPLOYMENT.md
  VENDOR_COLUMN_RECONCILIATION.md
tests/
```

SSH keys, credentials, CSV files, logs, archives, hash files, completion markers, and environment-local configuration are excluded by `.gitignore`.

## Dataset contract

### Full replacements

SalesJack stages each file and replaces the complete target dataset. A valid header-only file represents an empty source table.

| Dataset | Primary key |
|---|---|
| Branch | `BranchID` |
| Customer | `CustomerID` |
| CustomerAddress | `CustomerAddressID` |
| CustomerContact | `CustomerContactID` |
| CustomerType | `CustomerTypeID` |
| Department | `DepartmentID` |
| Job | `JobID` |
| OrderStatus | `OrderStatusID` |
| OrderHeader | `OrderID` |
| Per | `PerID` |
| Product | `ProductID` |
| ProductGroup | `ProductGroupID` |
| ProductType | `ProductType` |
| PurchaseOrderHeader | `PurchaseOrderID` |
| Region | `RegionID` |
| SalesRep | `SalesRepID` |
| SaleType | `SaleTypeID` |
| SellPriceProfile | `SellPriceProfileID` |
| SellPriceRule | `SellPriceRuleID` |
| Supplier | `SupplierID` |
| SupplierType | `SupplierTypeID` |
| Users | `UserID` |

### Invoice range replacement

`InvoiceHeader` and `InvoiceLine` are one atomic package for a declared `InvoiceDate` range.

| Dataset | Primary key | Selection |
|---|---|---|
| InvoiceHeader | `InvoiceID` | `InvoiceDate >= RangeStart AND InvoiceDate < RangeEndExclusive` |
| InvoiceLine | `InvoiceLineID` | All lines belonging to selected invoices |

SalesJack must stage both files, validate them, remove the target invoice range and related lines, insert the complete staged package, and commit once. If either file fails, neither file is applied.

### Order child bundle replacement

`OrderHeader` is exported as a nightly full replacement because BisTrack can change `OrderHeader.InvoiceID` without updating `OrderHeader.DateTimeLastModified`.

`OrderLine` and `OrderLinePriceInfo` remain one atomic modified child package selected by the parent header modification timestamp. When the full snapshot is excluded, the modified package also includes a range-scoped `OrderHeader` manifest so SalesJack receives the selected parent keys even when an order has no remaining child rows.

| Dataset | Primary key | Selection |
|---|---|---|
| OrderHeader | `OrderID` | Full replacement from the current source table |
| OrderLine | `OrderLineID` | All lines belonging to orders where `OrderHeader.DateTimeLastModified >= RangeStart AND OrderHeader.DateTimeLastModified < RangeEndExclusive` |
| OrderLinePriceInfo | `OrderLineID` | All price rows belonging to selected order lines |

SalesJack replaces the full OrderHeader dataset nightly. For child rows, SalesJack replaces all OrderLine and OrderLinePriceInfo rows for the staged modified orders so removed or changed lines do not remain downstream. In child-only sends, the `OrderHeader_MODIFIED` file is a parent-key manifest for deletion scope, not the authoritative header dataset.

### SalesAnalysis3 range replacement

| Dataset | Range column | Validation key |
|---|---|---|
| SalesAnalysis3 | `DocumentDate` | `DocumentType, DocumentID, DocumentLineID, ProductID, ProductType` |

The five-column combination is a validation key, not a guaranteed unique database key.

A production review examined every day from January 1, 2022 through the current 2026 data. It found 1,137 duplicate key groups containing 2,274 rows, all on January 31, 2026. Every affected group contained two rows that were exactly equal across the delivered source fields. Deduplicating those rows matched all 950 invoice headers and all 66 credit-note headers tested; counting both copies doubled sales, cost, and quantity for affected documents.

The raw landing layer retains the delivered files unchanged. The curated SalesAnalysis3 model suppresses only rows that are exactly equal across all delivered columns. A repeated five-column validation key with any differing delivered value is retained and flagged for review. BTTest contains SalesAnalysis3 data only through October 21, 2024, so the January 2026 production defect is not present in the test payloads.

### Vendor-requested columns

BTTest and production verification confirmed that `JobID`, `Deleted`, and `JobReference` exist and are already exported by Job. The requested Customer `Group2`, `Group3`, `LanguageID`, `CreatedByID`, and `FirstPurchaseDate` fields do not exist in Dunn's Customer table. `OrderLine.RequiresStock`, `Region.Deleted`, and `Users.LanguageID` also do not exist. SalesJack approved NULL placeholders for unavailable fields. Their headers are included and every row contains an unquoted empty CSV field. Similarly named BisTrack columns have different business meanings and are not substituted. See [the vendor column reconciliation](docs/VENDOR_COLUMN_RECONCILIATION.md).

## CSV rules

- Encoding: UTF-8.
- Header row is always present.
- SQL `NULL`: unquoted empty field, such as `,,`.
- Empty string: quoted empty string, `""`.
- Text values: quoted.
- Embedded quotes: doubled according to CSV rules.
- Carriage returns, line feeds, and tabs inside text: converted to spaces.
- Dates and timestamps use stable, culture-independent output.
- Header-only files are valid.
- The exporter validates header order, field count, record count, key presence, and duplicate-key rules.

## Local runtime layout

```text
C:\Scripts\SalesJack\
  SalesJackDataExport.ps1
  SalesJackDataExport-Production.ps1
  Data\
    Archive\
  Logs\
  ssh\
```

Service accounts:

BTTest:

- SQL Server Agent: `DLC\awsqlw2202agent`
- SQL Database Engine: `DLC\awsqlw2202dbengine`

Production:

- SQL Server Agent: `DLC\awsql2201agent`
- SQL Database Engine: `DLC\awsql2201dbengine`

The SQL Agent account requires:

- Read and execute on the script and WinSCP binaries.
- Modify on `Data` and `Logs`.
- Read on the private SFTP key.
- No access to private keys is granted through the repository.

The Database Engine account requires Modify on `Data` because SQL Server creates the CSV files.

## Production runtime gate

The production-only export script is `src/powershell/SalesJackDataExport-Production.ps1`.
It runs only on `AZ-SQLW22-01`, targets `btprod`, calls `dbo.1782SalesJackDataExport`, and is used by the package builder.

The production nightly runner is `src/powershell/Invoke-SalesJackProductionNightlyRun.ps1`. It builds one isolated package, publishes it to SFTP, moves the local package folder to `Data\Archive`, and applies retention only to one-day nightly folders. See [the production nightly runbook](docs/PRODUCTION_NIGHTLY_RUN.md).

## PowerShell execution

Full BTTest export and local archive:

```powershell
& 'C:\Scripts\SalesJack\SalesJackDataExport.ps1' `
    -ExportData ALL `
    -ArchiveAfterValidation
```

Invoice package:

```powershell
& 'C:\Scripts\SalesJack\SalesJackDataExport.ps1' `
    -ExportData InvoicePackage `
    -RangeStart ([datetime]'2024-10-01') `
    -RangeEndExclusive ([datetime]'2024-11-01') `
    -ArchiveAfterValidation
```

Order package:

```powershell
& 'C:\Scripts\SalesJack\SalesJackDataExport.ps1' `
    -ExportData OrderPackage `
    -RangeStart ([datetime]'2025-07-01') `
    -RangeEndExclusive ([datetime]'2025-08-01') `
    -ArchiveAfterValidation
```

SalesAnalysis3 range:

```powershell
& 'C:\Scripts\SalesJack\SalesJackDataExport.ps1' `
    -ExportData SalesAnalysis3 `
    -RangeStart ([datetime]'2024-08-01') `
    -RangeEndExclusive ([datetime]'2024-09-01') `
    -ArchiveAfterValidation
```

Generate the seven-file vendor schema-test package locally:

```powershell
& 'C:\Scripts\SalesJack\New-SalesJackSchemaTestPackage.ps1'
```

The generator exports Customer, Job, Region, Users, and the complete Order package. It uses the proven July 2025 OrderHeader modification range, assigns one UTC generation timestamp and PackageID, and stages seven CSV files without uploading them.

Do not use `-EnableSftp` to publish one component of a larger nightly or backfill package. Publish the completed staging folder once:

```powershell
& 'C:\Scripts\SalesJack\Publish-SalesJackPackage.ps1' \
    -StagingFolder 'C:\Scripts\SalesJack\Data\SchemaReview_YYYYMMDDTHHMMSSZ' \
    -ExpectedCsvCount 7 \
    -RemoteDate ([datetime]'2026-08-28')
```

The package publisher creates and validates one HASH per CSV, refuses an occupied remote date folder, uploads every payload as `.part`, verifies byte counts, publishes all final payload names, and writes one `/.status/.DONE` marker last. It retains the local package until SalesJack confirms ingestion.

## Target SFTP contract

SalesJack provides an Azure Blob Storage SFTP endpoint. The operational contract is defined in [`docs/SFTP_PUBLICATION_PROTOCOL.md`](docs/SFTP_PUBLICATION_PROTOCOL.md).

| Item | Contract |
|---|---|
| Transport | SFTP over SSH, TCP 22 |
| Authentication | Dedicated RSA-4096 key pair |
| Daily inbound directory | `/YYYY-MM-DD` |
| Status directory | `/YYYY-MM-DD/.status` |
| Integrity | SHA-256 |
| Completion signal | One zero-byte `/YYYY-MM-DD/.status/.DONE` marker per nightly folder |
| Processing | Asynchronous |
| Result | `.ack` or `.error` status with loaded counts and error detail |
| Schedule window | Nightly between 7:00 PM and 5:00 AM local time |

Recommended integrity implementation: one `<csv filename>.HASH` file per CSV containing the lowercase 64-character SHA-256 hexadecimal value.

Required publication order:

1. Create or verify the dated remote directory and its `.status` subdirectory.
2. Generate one lowercase SHA-256 `<csv filename>.HASH` file for every CSV.
3. Refuse publication if a final filename, temporary filename, or nightly `.DONE` marker already exists.
4. Upload every CSV and HASH file using a temporary `.part` suffix.
5. Verify the remote byte count for every temporary upload.
6. Rename all temporary payload files to their final names.
7. Confirm that no payload `.part` files remain.
8. Write one zero-byte `/YYYY-MM-DD/.status/.DONE` marker.
9. Poll or retrieve the nightly result from the dated `.status` directory.
10. Move the local package folder to `Data\Archive` after successful publication. The archive is the resend and audit source.

The folder-level `.DONE` marker is authoritative. Per-file `.csv.DONE` markers are not generated.

Local package folders are operational evidence. One-day nightly folders in `Archive` are retained for 15 days by default. Manual catch-up and backfill evidence folders are not automatically deleted.

## SFTP security

- Never commit or transmit a private key.
- SalesJack receives only the OpenSSH public key.
- WinSCP automation uses a converted PuTTY `.ppk` copy of the same private key.
- Strict host-key verification remains enabled.
- Do not use accept-any-host-key settings.
- Azure rotates host keys. Approved current and future East US fingerprints must be obtained from Microsoft and configured as explicit alternatives.
- The outbound firewall should use the Azure Storage destination/service model rather than a single permanent destination IP because Azure Storage endpoints do not have static IP addresses.
- The SQL Agent service account receives read-only access to the private key.
- Authentication and session logs must not contain private-key material or passphrases.

## Tested evidence

| Test | Result |
|---|---|
| Phase 1 reference datasets | Passed interactively and under SQL Agent |
| Phase 2 master datasets | Passed |
| Product full replacement | 804,103 rows; 188,551,280-byte CSV |
| PurchaseOrderHeader full replacement | 657,955 rows; 24,096,924-byte CSV |
| Invoice October 2024 range | 39,419 headers; 106,421 lines; zero orphan lines |
| Order July 2025 modified range | 66 headers; 128 lines; 128 price rows; zero orphans |
| SalesAnalysis3 August 2024 range | 185,493 rows; no missing key components or duplicate groups |
| SalesAnalysis3 five-year production duplicate review | 1,137 exact duplicate groups, all on January 31, 2026; curated deduplication reconciles to every tested header |
| OrderHeader line-change detection | Header modification timestamp advanced for tested line changes |
| OrderHeader custom index | Index seek; 3 logical reads; 0 ms measured execution |
| SFTP network and host verification | Passed |
| RSA-4096 SFTP authentication | Passed |
| Controlled SFTP write, list, and delete test | Passed |
| Initial schema-review delivery | 33 CSV and 33 HASH files passed; SalesJack manually created the authoritative folder marker for ingestion testing |
| Schema validation package | 7 CSV and 7 HASH files delivered; SalesJack confirmed schema and NULL placeholders |
| Three-year production backfill | `/2026-09-03`, `/2026-09-04`, and `/2026-09-05` processed by SalesJack |
| Production catch-up package | `/2026-09-08`; 27 CSV, 27 HASH, one folder-level `.DONE`; no `.part` files |

## Production operations

The production release is active enough for scheduled nightly operation after the deployed runner is current with `main`.

1. Keep `C:\Scripts\SalesJack\Data` clear of loose manual CSV files.
2. Let the nightly runner create isolated `ProductionPackage_*` staging folders.
3. Treat SFTP publication success as the local archive point.
4. Keep published packages in `Data\Archive` for resend and audit.
5. Retention deletes only one-day nightly folders in `Archive` after the configured retention window.
6. Retain manual catch-up and backfill evidence until SalesJack validation and internal audit needs are complete.

Rollback consists of disabling the SQL Agent jobs, removing the deployed PowerShell release, and dropping only the SalesJack-specific production objects and approved custom indexes.

## Known implementation gaps

- Automated SalesJack `.ack` and `.error` polling is not implemented. Current operation archives after successful SFTP publication because SalesJack is not expected to provide machine-readable acknowledgement files.
- OrderHeader is now a full replacement because InvoiceID can change without DateTimeLastModified changing.
- Child-only order packages retain a range-scoped OrderHeader manifest so SalesJack can delete stale child rows when a selected order has no remaining lines.
- Alerting and operational ownership need final production handoff.
- SalesJack file-size limits and the exact acknowledgement/error status schema remain to be confirmed.
- Azure host-key rotation must be handled using explicit Microsoft-published East US fingerprints.

## Operational rule

A file is not delivered because it exists locally. The nightly folder is released only after validation, hashing, complete remote publication, and creation of the single `.status/.DONE` marker.

A package is successful only when SalesJack returns a successful acknowledgement with expected loaded row counts.
