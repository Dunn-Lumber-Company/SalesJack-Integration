# SalesJack Vendor Column Reconciliation

## Decision

Only source-backed BisTrack fields are exported. Missing fields are not
fabricated, populated with constants, or mapped to columns with different
business meanings.

Verification was performed in BTTest using
`src/sql/007_Verify_Requested_Columns_BTTest.sql`.

| Dataset | Requested field | BTTest result | Export disposition |
|---|---|---|---|
| Customer | Group2 | Not present | Unavailable; omit |
| Customer | Group3 | Not present | Unavailable; omit |
| Customer | LanguageID | Not present | Unavailable; omit |
| Customer | CreatedByID | Not present | Unavailable; omit |
| Customer | FirstPurchaseDate | Not present | Unavailable; omit |
| Job | JobID | Present as `int NOT NULL` | Already exported |
| Job | Deleted | Present as `tinyint NOT NULL` | Already exported |
| Job | JobReference | Present as `varchar(50) NOT NULL` | Already exported |
| OrderLine | RequiresStock | Not present | Unavailable; omit |
| Region | Deleted | Not present | Unavailable; omit |
| Users | LanguageID | Not present | Unavailable; omit |

## Rejected candidate mappings

The discovery query returned similarly named columns. None has the requested
business meaning:

| Requested field | Candidate | Reason rejected |
|---|---|---|
| Customer.Group2 / Group3 | GroupAccountType | Describes group-account behavior, not vendor Group2/Group3 attributes |
| Customer.Group2 / Group3 | GroupAccountParentID | Parent account relationship already exported under its correct name |
| Customer.CreatedByID | DateTimeCreated | Timestamp, not creator identity |
| Customer.FirstPurchaseDate | AllowPurchasingCards | Purchasing-card permission, not a transaction date |
| OrderLine.RequiresStock | StockBatchID | Batch reference, not a stock-requirement flag |
| OrderLine.RequiresStock | StockAllocationID | Allocation reference, not a stock-requirement flag |
| OrderLine.RequiresStock | StockReservationID | Reservation reference, not a stock-requirement flag |
| OrderLine.RequiresStock | StockPerConversion | Quantity conversion, not a stock-requirement flag |
| OrderLine.RequiresStock | StockTransferred | Transfer status, not a stock-requirement flag |

## Test-package scope

The revised schema-review package contains seven CSV files:

- Customer
- Job
- Region
- Users
- OrderHeader
- OrderLine
- OrderLinePriceInfo

The complete package uses one shared UTC generation timestamp and PackageID.
Publication creates one HASH per CSV and one folder-level
`/YYYY-MM-DD/.status/.DONE` marker after every payload is complete.
