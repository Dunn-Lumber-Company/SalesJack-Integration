[CmdletBinding(SupportsShouldProcess = $true)]
param
(
    [Parameter(Mandatory = $true)]
    [string]$PackageName,

    [string]$PendingAckFolder = 'C:\Scripts\SalesJack\Data\PendingAck',

    [string]$ArchiveFolder = 'C:\Scripts\SalesJack\Data\Archive',

    [switch]$SalesJackConfirmed
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
    Moves a published SalesJack package from PendingAck to Archive after
    SalesJack confirms successful ingestion by email, ticket, or future status file.
#>

if (-not $SalesJackConfirmed.IsPresent)
{
    throw 'SalesJackConfirmed is required before moving a package into Archive.'
}

if ($PackageName -match '[\\/]' -or [string]::IsNullOrWhiteSpace($PackageName))
{
    throw 'PackageName must be a folder name only, not a path.'
}

if (-not (Test-Path -LiteralPath $PendingAckFolder -PathType Container))
{
    throw "Pending acknowledgement folder does not exist: $PendingAckFolder"
}

if (-not (Test-Path -LiteralPath $ArchiveFolder -PathType Container))
{
    New-Item -Path $ArchiveFolder -ItemType Directory -Force | Out-Null
}

$source = Join-Path $PendingAckFolder $PackageName
$destination = Join-Path $ArchiveFolder $PackageName

if (-not (Test-Path -LiteralPath $source -PathType Container))
{
    throw "Pending package folder does not exist: $source"
}

if (Test-Path -LiteralPath $destination)
{
    throw "Archive destination already exists: $destination"
}

$csvFiles = @(Get-ChildItem -LiteralPath $source -Filter '*.csv' -File)
$hashFiles = @(Get-ChildItem -LiteralPath $source -Filter '*.HASH' -File)

if ($csvFiles.Count -eq 0)
{
    throw "Pending package contains no CSV files: $source"
}

if ($hashFiles.Count -ne $csvFiles.Count)
{
    throw "Pending package HASH count does not match CSV count. CSV=$($csvFiles.Count); HASH=$($hashFiles.Count)."
}

if ($PSCmdlet.ShouldProcess($PackageName, 'Move acknowledged SalesJack package to Archive'))
{
    Move-Item -LiteralPath $source -Destination $ArchiveFolder -ErrorAction Stop

    [pscustomobject]@{
        PackageName = $PackageName
        ArchivedPath = $destination
        CsvCount = $csvFiles.Count
        HashCount = $hashFiles.Count
        Result = 'ARCHIVED_AFTER_SALESJACK_CONFIRMATION'
    }
}
