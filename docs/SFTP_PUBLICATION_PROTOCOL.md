# SalesJack SFTP Publication Protocol

## Purpose

This contract defines when a dated SalesJack SFTP folder is complete and safe to ingest. A complete folder is published as one package from an isolated staging directory. Individual export invocations do not publish completion markers for a multi-file package.

## Remote layout

```text
/YYYY-MM-DD/
  Dataset_....csv
  Dataset_....csv.HASH
  .status/
    .DONE
```

Each CSV has one matching HASH file. Each dated nightly folder has one completion marker.

## Integrity files

For every CSV named:

```text
Dataset_....csv
```

Dunn publishes:

```text
Dataset_....csv.HASH
```

The HASH file contains only the lowercase 64-character SHA-256 hexadecimal digest of the CSV bytes. It has no byte-order mark and no trailing newline.

## Completion marker

The authoritative completion signal is:

```text
/YYYY-MM-DD/.status/.DONE
```

The marker is zero bytes.

It is written only after every CSV and HASH file for the nightly payload has:

1. Uploaded successfully.
2. Passed remote byte-count verification.
3. Been renamed from its temporary `.part` name to its final name.
4. Left no payload `.part` files in the dated directory.

Per-file `.csv.DONE` files are not part of the contract.

SalesJack must not ingest a dated folder before the folder-level `.status/.DONE` marker exists.

## Safe publication sequence

1. Validate all source CSV files locally.
2. Generate every SHA-256 HASH file locally.
3. Connect using the dedicated RSA-4096 SSH key and strict host-key verification.
4. Create the dated directory and `.status` directory when absent.
5. Fail without overwriting if the dated payload directory or status directory contains any existing file.
6. Upload all CSV and HASH files with a `.part` suffix.
7. Compare every remote temporary file size with its local file size.
8. Rename all payload files to their final names.
9. Confirm no payload `.part` files remain.
10. Upload the zero-byte completion marker as `.DONE.part`.
11. Verify that the remote marker is zero bytes.
12. Rename it to `.status/.DONE`.
13. Retain the local CSV and HASH package until SalesJack acknowledges ingestion.
14. Archive the acknowledged package according to the retention policy.

## Failure behavior

A failed run must not create the final `.status/.DONE` marker.

Final or temporary files left by a failed run require operator review. The job must not overwrite or delete them automatically.

If the final completion marker already exists, the exporter must stop. A completed nightly folder is immutable.

## Current test evidence

The controlled schema-review delivery to `/2026-08-25` completed with:

- Package ID: `0abf686b329743159e52bd9102a67cdb`
- 33 CSV files
- 33 SHA-256 HASH files
- 417,805,991 CSV bytes
- No remaining `.part` files

The initial test included per-file completion markers based on earlier guidance. SalesJack manually created the authoritative `/2026-08-25/.status/.DONE` marker for ingestion testing. Future runs use only the folder-level marker. The complete-folder workflow is implemented by `src/powershell/Publish-SalesJackPackage.ps1` and requires a controlled SFTP validation before production use.
