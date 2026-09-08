[CmdletBinding()]
param
(
    [string]$PackageScriptPath = 'C:\Scripts\SalesJack\New-SalesJackProductionPackage.ps1',

    [string]$PublishScriptPath = 'C:\Scripts\SalesJack\Publish-SalesJackPackage.ps1',

    [Nullable[datetime]]$RangeStart,

    [Nullable[datetime]]$RangeEndExclusive,

    [datetime]$RemoteDate = (Get-Date),

    [string]$ArchiveFolder = 'C:\Scripts\SalesJack\Data\Archive',

    [ValidateRange(1, 365)]
    [int]$ArchiveRetentionDays = 15,

    [switch]$ExcludeFullSnapshot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RootFolder = 'C:\Scripts\SalesJack'
$LogFolder = Join-Path $RootFolder 'Logs'
$script:RemoteDateLockStream = $null

<#
    Runs one production SalesJack package end to end.

    Default scheduled behavior:
      - RangeStart: yesterday at 00:00
      - RangeEndExclusive: today at 00:00
      - Remote folder: /yyyy-MM-dd for the run date
      - Includes current FULL snapshot files
      - Publishes CSV and HASH files first
      - Publishes one folder-level /.status/.DONE marker last
      - Moves the published staging folder into Data\Archive
      - Removes archived production package folders older than retention
#>

if (-not (Test-Path -LiteralPath $PackageScriptPath -PathType Leaf))
{
    throw "Package script does not exist: $PackageScriptPath"
}

if (-not (Test-Path -LiteralPath $PublishScriptPath -PathType Leaf))
{
    throw "Publish script does not exist: $PublishScriptPath"
}

$runDate = (Get-Date).Date

[datetime]$effectiveRangeStart = if ($null -eq $RangeStart)
{
    $runDate.AddDays(-1)
}
else
{
    [datetime]$RangeStart
}

[datetime]$effectiveRangeEndExclusive = if ($null -eq $RangeEndExclusive)
{
    $runDate
}
else
{
    [datetime]$RangeEndExclusive
}

if ($effectiveRangeStart.Date -ge $effectiveRangeEndExclusive.Date)
{
    throw 'RangeStart must be earlier than RangeEndExclusive.'
}

if (-not (Test-Path -LiteralPath $LogFolder -PathType Container))
{
    throw "Log folder does not exist: $LogFolder"
}

if (-not (Test-Path -LiteralPath $ArchiveFolder -PathType Container))
{
    throw "Archive folder does not exist: $ArchiveFolder"
}

$remoteDateKey = $RemoteDate.ToString('yyyy-MM-dd')
$remoteDateLockPath = Join-Path $LogFolder ("SalesJackPublish_{0}.lock" -f $remoteDateKey)

try
{
    try
    {
        $script:RemoteDateLockStream = [System.IO.File]::Open(
            $remoteDateLockPath,
            [System.IO.FileMode]::OpenOrCreate,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None
        )
    }
    catch [System.IO.IOException]
    {
        throw "Another SalesJack publication is already targeting /$remoteDateKey."
    }

    $packageName = 'Daily_{0}_{1}' -f $effectiveRangeStart.ToString('yyyyMMdd'), $effectiveRangeEndExclusive.ToString('yyyyMMdd')
    $expectedCsvCount = if ($ExcludeFullSnapshot.IsPresent) { 6 } else { 27 }

    if ($ExcludeFullSnapshot.IsPresent)
    {
        $packageOutput = & $PackageScriptPath -PackageName $packageName -RangeStart $effectiveRangeStart -RangeEndExclusive $effectiveRangeEndExclusive -ExpectedCsvCount $expectedCsvCount
    }
    else
    {
        $packageOutput = & $PackageScriptPath -PackageName $packageName -RangeStart $effectiveRangeStart -RangeEndExclusive $effectiveRangeEndExclusive -IncludeFullSnapshot -ExpectedCsvCount $expectedCsvCount
    }

    if ($LASTEXITCODE -ne 0)
    {
        throw "Production package creation failed with exit code $LASTEXITCODE."
    }

    [string]$stagingFolder = $packageOutput |
        Where-Object { $null -ne $_.PSObject.Properties['StagingFolder'] } |
        Select-Object -First 1 -ExpandProperty StagingFolder

    if ([string]::IsNullOrWhiteSpace($stagingFolder))
    {
        throw 'Production package creation did not return a staging folder.'
    }

    & $PublishScriptPath -StagingFolder $stagingFolder -ExpectedCsvCount $expectedCsvCount -RemoteDate $RemoteDate

    if ($LASTEXITCODE -ne 0)
    {
        throw "Production package publication failed with exit code $LASTEXITCODE."
    }

    $stagingFolderItem = Get-Item -LiteralPath $stagingFolder -ErrorAction Stop
    $archiveDestination = Join-Path $ArchiveFolder $stagingFolderItem.Name

    if (Test-Path -LiteralPath $archiveDestination)
    {
        throw "Archive destination already exists: $archiveDestination"
    }

    Move-Item -LiteralPath $stagingFolder -Destination $ArchiveFolder -ErrorAction Stop
    Write-Host "Archived published package folder to $archiveDestination."

    $retentionCutoff = (Get-Date).AddDays(-$ArchiveRetentionDays)
    $expiredPackageFolders = @(
        Get-ChildItem -LiteralPath $ArchiveFolder -Directory |
            Where-Object {
                if ($_.LastWriteTime -ge $retentionCutoff)
                {
                    return $false
                }

                if ($_.Name -notmatch '^ProductionPackage_Daily_(?<Start>\d{8})_(?<End>\d{8})_\d{8}T\d{6}Z

    Write-Host 'SALESJACK PRODUCTION NIGHTLY RUN: PASSED' -ForegroundColor Green
}
finally
{
    if ($null -ne $script:RemoteDateLockStream)
    {
        $script:RemoteDateLockStream.Dispose()
        $script:RemoteDateLockStream = $null
    }
}
)
                {
                    return $false
                }

                $packageStart = [datetime]::ParseExact(
                    $Matches.Start,
                    'yyyyMMdd',
                    [System.Globalization.CultureInfo]::InvariantCulture
                )

                $packageEnd = [datetime]::ParseExact(
                    $Matches.End,
                    'yyyyMMdd',
                    [System.Globalization.CultureInfo]::InvariantCulture
                )

                return $packageEnd -eq $packageStart.AddDays(1)
            }
    )

    foreach ($expiredPackageFolder in $expiredPackageFolders)
    {
        Remove-Item -LiteralPath $expiredPackageFolder.FullName -Recurse -Force -ErrorAction Stop
        Write-Host "Removed expired archived nightly package folder $($expiredPackageFolder.Name)."
    }

    Write-Host 'SALESJACK PRODUCTION NIGHTLY RUN: PASSED' -ForegroundColor Green
}
finally
{
    if ($null -ne $script:RemoteDateLockStream)
    {
        $script:RemoteDateLockStream.Dispose()
        $script:RemoteDateLockStream = $null
    }
}
