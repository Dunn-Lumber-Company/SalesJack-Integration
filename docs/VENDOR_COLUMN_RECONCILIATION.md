# SalesJack Vendor Column Reconciliation

## Decision

Source-backed BisTrack fields retain their native values. Vendor-required
fields that are unavailable in Dunn's BisTrack schema are included as named
CSV columns with unquoted empty fields representing SQL NULL. They are not
mapped to columns with different business meanings.

Verification was performed independently against both `BTTest` and production
`btprod` using `src/sql/007_Verify_Requested_Columns_BTTest.sql`, with only the
database selected by the initial `USE` statement changed. Both databases
returned the same schema results.

| Dataset | Requested field | BTTest result | btprod result | Export disposition |
|---|---|---|---|---|
| Customer | Group2 | Not present | Not present | NULL placeholder |
| Customer | Group3 | Not present | Not present | NULL placeholder |
| Customer | LanguageID | Not present | Not present | NULL placeholder |
| Customer | CreatedByID | Not present | Not present | NULL placeholder |
| Customer | FirstPurchaseDate | Not present | Not present | NULL placeholder |
| Job | JobID | `int NOT NULL` | `int NOT NULL` | Already exported |
| Job | Deleted | `tinyint NOT NULL` | `tinyint NOT NULL` | Already exported |
| Job | JobReference | `varchar(50) NOT NULL` | `varchar(50) NOT NULL` | Already exported |
| OrderLine | RequiresStock | Not present | Not present | NULL placeholder |
| Region | Deleted | Not present | Not present | NULL placeholder |
| Users | LanguageID | Not present | Not present | NULL placeholder |

The production Job sample also confirmed populated source values, including
active and deleted records. No schema discrepancy exists between BTTest and
btprod for the requested fields.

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

## Placeholder encoding

SalesJack confirmed that unavailable fields may be supplied as placeholders or
NULL values. Each required header is present. Every data row contains an
unquoted empty CSV field for the unavailable value. This matches the export
contract's existing SQL NULL representation and preserves a stable schema.
