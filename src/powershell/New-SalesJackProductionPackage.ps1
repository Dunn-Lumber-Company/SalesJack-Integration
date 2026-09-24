[CmdletBinding()]
param
(
    [string]$ExportScriptPath = 'C:\Scripts\SalesJack\SalesJackDataExport-Production.ps1',

    [string]$DataFolder = 'C:\Scripts\SalesJack\Data',

    [ValidatePattern('^[A-Za-z0-9_-]+$')]
    [string]$PackageName = 'Daily',

    [Parameter(Mandatory = $true)]
    [datetime]$RangeStart,

    [Parameter(Mandatory = $true)]
    [datetime]$RangeEndExclusive,

    [switch]$IncludeFullSnapshot,

    [ValidateRange(1, 10000)]
    [Nullable[int]]$ExpectedCsvCount
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SalesJackRootFolder = Split-Path -Parent $DataFolder
$LogFolder = Join-Path $SalesJackRootFolder 'Logs'
$PackageBuildLockPath = Join-Path $LogFolder 'SalesJackProductionPackageBuild.lock'
$script:PackageBuildLockStream = $null
$script:MovedSourceCsvPaths = @()

trap
{
    if ($null -ne $script:PackageBuildLockStream)
    {
        $script:PackageBuildLockStream.Dispose()
        $script:PackageBuildLockStream = $null
    }

    throw $_
}

<#
    Builds one isolated production SalesJack package.

    Package contents:
      - Optional current FULL snapshot files from -ExportData ALL, including OrderHeader.
      - One InvoicePackage range.
      - One modified order range. Default nightly uses OrderChildPackage because full OrderHeader is present. ExcludeFullSnapshot uses OrderPackage so selected parent keys are transmitted.
      - One SalesAnalysis3 range.

    This script generates and stages CSV files only. It does not create HASH
    files, publish to SFTP, archive, or create a DONE marker.
#>

if (-not (Test-Path -LiteralPath $ExportScriptPath -PathType Leaf))
{
    throw "Export script does not exist: $ExportScriptPath"
}

if (-not (Test-Path -LiteralPath $DataFolder -PathType Container))
{
    throw "Data folder does not exist: $DataFolder"
}

if ($RangeStart.Date -ge $RangeEndExclusive.Date)
{
    throw 'RangeStart must be earlier than RangeEndExclusive.'
}

if (-not (Test-Path -LiteralPath $LogFolder -PathType Container))
{
    throw "Log folder does not exist: $LogFolder"
}

try
{
    $script:PackageBuildLockStream = [System.IO.File]::Open(
        $PackageBuildLockPath,
        [System.IO.FileMode]::OpenOrCreate,
        [System.IO.FileAccess]::ReadWrite,
        [System.IO.FileShare]::None
    )
}
catch [System.IO.IOException]
{
    throw 'Another SalesJack production package build is already running.'
}

if ($null -eq $ExpectedCsvCount)
{
    $ExpectedCsvCount = if ($IncludeFullSnapshot.IsPresent) { 27 } else { 6 }
}

$generatedUtc = [datetime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$packageID = [guid]::NewGuid().ToString('N')
$stagingFolder = Join-Path $DataFolder ("ProductionPackage_{0}_{1}" -f $PackageName, $generatedUtc)

New-Item -Path $stagingFolder -ItemType Directory -ErrorAction Stop | Out-Null

function Invoke-ProductionExport
{
    param
    (
        [Parameter(Mandatory = $true)]
        [string]$Dataset,

        [Nullable[datetime]]$PackageRangeStart,

        [Nullable[datetime]]$PackageRangeEndExclusive,

        [Parameter(Mandatory = $true)]
        [int]$ExpectedGeneratedCsvCount
    )

    $beforeCsvPaths = @(Get-ChildItem -LiteralPath $DataFolder -Filter '*.csv' -File | Select-Object -ExpandProperty FullName)

    if ($null -ne $PackageRangeStart -and $null -ne $PackageRangeEndExclusive)
    {
        & $ExportScriptPath -ExportData $Dataset -RangeStart $PackageRangeStart -RangeEndExclusive $PackageRangeEndExclusive
    }
    else
    {
        & $ExportScriptPath -ExportData $Dataset
    }

    if ($LASTEXITCODE -ne 0)
    {
        throw "$Dataset export failed with exit code $LASTEXITCODE."
    }

    $newCsvFiles = @(Get-ChildItem -LiteralPath $DataFolder -Filter '*.csv' -File | Where-Object FullName -notin $beforeCsvPaths | Sort-Object Name)

    if ($newCsvFiles.Count -ne $ExpectedGeneratedCsvCount)
    {
        throw "$Dataset expected $ExpectedGeneratedCsvCount CSV file(s) but generated $($newCsvFiles.Count)."
    }

    return $newCsvFiles
}

function Move-ToProductionPackage
{
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo[]]$Files
    )

    foreach ($file in $Files)
    {
        $baseName = $file.BaseName
        $newName = $null

        if ($baseName -match '^(?<Dataset>[^_]+)_(?<Mode>RANGE|MODIFIED)_(?<Start>\d{8})_(?<End>\d{8})_\d{14}$')
        {
            $newName = ('{0}_{1}_{2}_{3}_{4}_{5}.csv' -f $Matches.Dataset, $Matches.Mode, $Matches.Start, $Matches.End, $generatedUtc, $packageID)
        }
        elseif ($baseName -match '^(?<Dataset>[^_]+)_\d{14}$')
        {
            $newName = ('{0}_FULL_{1}_{2}.csv' -f $Matches.Dataset, $generatedUtc, $packageID)
        }
        else
        {
            throw "Unrecognized SalesJack filename: $($file.Name)"
        }

        $destination = Join-Path $stagingFolder $newName

        if (Test-Path -LiteralPath $destination)
        {
            throw "Staging file already exists: $destination"
        }

        Move-Item -LiteralPath $file.FullName -Destination $destination -ErrorAction Stop
        $script:MovedSourceCsvPaths += $file.FullName
    }
}

if ($IncludeFullSnapshot.IsPresent)
{
    $fullFiles = @(Invoke-ProductionExport -Dataset 'ALL' -ExpectedGeneratedCsvCount 22)
    Move-ToProductionPackage -Files $fullFiles
}

$invoiceFiles = @(Invoke-ProductionExport -Dataset 'InvoicePackage' -PackageRangeStart $RangeStart -PackageRangeEndExclusive $RangeEndExclusive -ExpectedGeneratedCsvCount 2)
$orderDataset = if ($IncludeFullSnapshot.IsPresent) { 'OrderChildPackage' } else { 'OrderPackage' }
$orderExpectedGeneratedCsvCount = if ($IncludeFullSnapshot.IsPresent) { 2 } else { 3 }
$orderFiles = @(
    Invoke-ProductionExport `
        -Dataset $orderDataset `
        -PackageRangeStart $RangeStart `
        -PackageRangeEndExclusive $RangeEndExclusive `
        -ExpectedGeneratedCsvCount $orderExpectedGeneratedCsvCount
)
$salesAnalysisFiles = @(Invoke-ProductionExport -Dataset 'SalesAnalysis3' -PackageRangeStart $RangeStart -PackageRangeEndExclusive $RangeEndExclusive -ExpectedGeneratedCsvCount 1)

Move-ToProductionPackage -Files (@($invoiceFiles) + @($orderFiles) + @($salesAnalysisFiles))

$stagedCsvFiles = @(Get-ChildItem -LiteralPath $stagingFolder -Filter '*.csv' -File | Sort-Object Name)
$remainingMovedSourceCsvPaths = @($script:MovedSourceCsvPaths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })

if ($remainingMovedSourceCsvPaths.Count -ne 0)
{
    throw "Package staging left $($remainingMovedSourceCsvPaths.Count) generated CSV file(s) in the Data folder."
}

if ($stagedCsvFiles.Count -ne $ExpectedCsvCount)
{
    throw "Expected $ExpectedCsvCount staged CSV files but found $($stagedCsvFiles.Count)."
}

$sidecarFiles = @(Get-ChildItem -LiteralPath $stagingFolder -File | Where-Object { $_.Name -like '*.HASH' -or $_.Name -like '*.DONE' -or $_.Name -like '*.part' })

if ($sidecarFiles.Count -ne 0)
{
    throw "Staging folder contains $($sidecarFiles.Count) sidecar or temporary files."
}

$summary = [pscustomobject]@{
    StagingFolder = $stagingFolder
    PackageID = $packageID
    GeneratedUTC = $generatedUtc
    RangeStart = $RangeStart.ToString('yyyy-MM-dd')
    RangeEndExclusive = $RangeEndExclusive.ToString('yyyy-MM-dd')
    IncludeFullSnapshot = $IncludeFullSnapshot.IsPresent
    ExpectedCsvCount = $ExpectedCsvCount
    ActualCsvCount = $stagedCsvFiles.Count
    TotalBytes = ($stagedCsvFiles | Measure-Object Length -Sum).Sum
}

$summary

$stagedCsvFiles | Select-Object Name, Length | Format-Table -AutoSize

Write-Host 'SALESJACK PRODUCTION PACKAGE CREATION: PASSED' -ForegroundColor Green

if ($null -ne $script:PackageBuildLockStream)
{
    $script:PackageBuildLockStream.Dispose()
    $script:PackageBuildLockStream = $null
}
