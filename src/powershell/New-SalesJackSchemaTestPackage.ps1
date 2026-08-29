[CmdletBinding()]
param
(
    [string]$ExportScriptPath = 'C:\Scripts\SalesJack\SalesJackDataExport.ps1',

    [string]$DataFolder = 'C:\Scripts\SalesJack\Data',

    [datetime]$OrderRangeStart = [datetime]'2025-07-01',

    [datetime]$OrderRangeEndExclusive = [datetime]'2025-08-01'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
    Generates an isolated seven-file schema-validation package:
      Customer, Job, Region, Users,
      OrderHeader, OrderLine, OrderLinePriceInfo.

    The Order package uses the previously validated July 2025 modified range.
    This script generates and stages files only. It does not hash, upload,
    archive, or create a completion marker.
#>

if (-not (Test-Path -LiteralPath $ExportScriptPath -PathType Leaf))
{
    throw "Export script does not exist: $ExportScriptPath"
}

if (-not (Test-Path -LiteralPath $DataFolder -PathType Container))
{
    throw "Data folder does not exist: $DataFolder"
}

if ($OrderRangeStart.Date -ge $OrderRangeEndExclusive.Date)
{
    throw 'OrderRangeStart must be earlier than OrderRangeEndExclusive.'
}

$generatedUtc = [datetime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$packageID = [guid]::NewGuid().ToString('N')
$stagingFolder = Join-Path $DataFolder "SchemaTest_$generatedUtc"

New-Item -Path $stagingFolder -ItemType Directory -ErrorAction Stop | Out-Null

$existingCsvPaths = @(
    Get-ChildItem -LiteralPath $DataFolder -Filter '*.csv' -File |
        Select-Object -ExpandProperty FullName
)

function Invoke-Export
{
    param
    (
        [Parameter(Mandatory = $true)]
        [string]$Dataset,

        [Nullable[datetime]]$RangeStart,

        [Nullable[datetime]]$RangeEndExclusive
    )

    if ($null -ne $RangeStart -and $null -ne $RangeEndExclusive)
    {
        & $ExportScriptPath `
            -ExportData $Dataset `
            -RangeStart $RangeStart `
            -RangeEndExclusive $RangeEndExclusive
    }
    else
    {
        & $ExportScriptPath -ExportData $Dataset
    }

    if ($LASTEXITCODE -ne 0)
    {
        throw "$Dataset export failed with exit code $LASTEXITCODE."
    }
}

foreach ($dataset in @('Customer', 'Job', 'Region', 'Users'))
{
    Invoke-Export -Dataset $dataset
}

Invoke-Export `
    -Dataset 'OrderPackage' `
    -RangeStart $OrderRangeStart `
    -RangeEndExclusive $OrderRangeEndExclusive

$newCsvFiles = @(
    Get-ChildItem -LiteralPath $DataFolder -Filter '*.csv' -File |
        Where-Object FullName -notin $existingCsvPaths |
        Sort-Object Name
)

if ($newCsvFiles.Count -ne 7)
{
    throw "Expected seven new CSV files but found $($newCsvFiles.Count)."
}

$expectedDatasets = @(
    'Customer',
    'Job',
    'OrderHeader',
    'OrderLine',
    'OrderLinePriceInfo',
    'Region',
    'Users'
)

$stagedDatasets = New-Object 'System.Collections.Generic.HashSet[string]'

foreach ($file in $newCsvFiles)
{
    $baseName = $file.BaseName
    $newName = $null
    $datasetName = $null

    if ($baseName -match
        '^(?<Dataset>[^_]+)_(?<Mode>RANGE|MODIFIED)_(?<Start>\d{8})_(?<End>\d{8})_\d{14}$')
    {
        $datasetName = $Matches.Dataset
        $newName = (
            '{0}_{1}_{2}_{3}_{4}_{5}.csv' -f
                $datasetName,
                $Matches.Mode,
                $Matches.Start,
                $Matches.End,
                $generatedUtc,
                $packageID
        )
    }
    elseif ($baseName -match '^(?<Dataset>[^_]+)_\d{14}$')
    {
        $datasetName = $Matches.Dataset
        $newName = (
            '{0}_FULL_{1}_{2}.csv' -f
                $datasetName,
                $generatedUtc,
                $packageID
        )
    }
    else
    {
        throw "Unrecognized SalesJack filename: $($file.Name)"
    }

    if ($datasetName -notin $expectedDatasets)
    {
        throw "Unexpected dataset generated for schema test: $datasetName"
    }

    if (-not $stagedDatasets.Add($datasetName))
    {
        throw "Duplicate dataset generated for schema test: $datasetName"
    }

    Copy-Item `
        -LiteralPath $file.FullName `
        -Destination (Join-Path $stagingFolder $newName) `
        -ErrorAction Stop
}

foreach ($expectedDataset in $expectedDatasets)
{
    if (-not $stagedDatasets.Contains($expectedDataset))
    {
        throw "Schema test package is missing $expectedDataset."
    }
}

$stagedFiles = @(
    Get-ChildItem -LiteralPath $stagingFolder -Filter '*.csv' -File |
        Sort-Object Name
)

[pscustomobject]@{
    StagingFolder = $stagingFolder
    PackageID = $packageID
    GeneratedUTC = $generatedUtc
    CsvCount = $stagedFiles.Count
    TotalBytes = ($stagedFiles | Measure-Object Length -Sum).Sum
} | Format-List

$stagedFiles |
    Select-Object Name, Length |
    Format-Table -AutoSize

Write-Host 'SALESJACK SCHEMA TEST PACKAGE: PASSED' -ForegroundColor Green
