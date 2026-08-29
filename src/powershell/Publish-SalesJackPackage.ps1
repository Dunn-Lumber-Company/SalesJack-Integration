[CmdletBinding()]
param
(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$StagingFolder,

    [datetime]$RemoteDate = (Get-Date),

    [ValidateRange(1, 10000)]
    [Nullable[int]]$ExpectedCsvCount
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
    Publishes one complete SalesJack package from an isolated staging folder.

    Contract:
      1. The staging folder contains only the CSV files for one complete package.
      2. One lowercase SHA-256 <filename>.HASH file is created per CSV.
      3. Every CSV and HASH uploads with a temporary .part suffix.
      4. Remote byte counts are verified before publication.
      5. All payloads are renamed to their final names.
      6. One zero-byte /YYYY-MM-DD/.status/.DONE marker is published last.

    This script refuses to publish into a dated folder containing existing
    payloads, temporary files, or a completion marker. It does not archive or
    delete the local package. Retain it until SalesJack acknowledges ingestion.
#>

$WinScpAssemblyPath = 'C:\Program Files (x86)\WinSCP\WinSCPnet.dll'
$SftpHostName = 'salesjacksftp01.blob.core.windows.net'
$SftpPortNumber = 22
$SftpUserName = 'salesjacksftp01.dunnlumber'
$SshHostKeyFingerprint = 'ecdsa-sha2-nistp256 256 4+nbdL+SufuAtC5yOB5w54AJi0CkR1M6QyltDFhU/tU'
$SshPrivateKeyPath = 'C:\Scripts\SalesJack\ssh\salesjack_rsa4096.ppk'
$LogFolder = 'C:\Scripts\SalesJack\Logs'

$RemoteDirectory = '/' + $RemoteDate.ToString('yyyy-MM-dd')
$RemoteStatusDirectory = $RemoteDirectory + '/.status'
$RemoteCompletionMarker = $RemoteStatusDirectory + '/.DONE'
$RemoteCompletionTemporary = $RemoteCompletionMarker + '.part'
$LogTimestamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
$SessionLogPath = Join-Path $LogFolder "SalesJack_PackagePublish_$LogTimestamp.log"

function Assert-RequiredFile
{
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf))
    {
        throw "Required file does not exist: $Path"
    }
}

if (-not (Test-Path -LiteralPath $StagingFolder -PathType Container))
{
    throw "Staging folder does not exist: $StagingFolder"
}

Assert-RequiredFile -Path $WinScpAssemblyPath
Assert-RequiredFile -Path $SshPrivateKeyPath

if (-not (Test-Path -LiteralPath $LogFolder -PathType Container))
{
    throw "Log folder does not exist: $LogFolder"
}

$csvFiles = @(
    Get-ChildItem -LiteralPath $StagingFolder -Filter '*.csv' -File |
        Sort-Object Name
)

if ($csvFiles.Count -eq 0)
{
    throw "No CSV files were found in $StagingFolder."
}

if ($null -ne $ExpectedCsvCount -and $csvFiles.Count -ne [int]$ExpectedCsvCount)
{
    throw "Expected $([int]$ExpectedCsvCount) CSV files but found $($csvFiles.Count)."
}

$packageIDs = New-Object 'System.Collections.Generic.HashSet[string]'
$generatedTimestamps = New-Object 'System.Collections.Generic.HashSet[string]'

foreach ($csvFile in $csvFiles)
{
    if ($csvFile.BaseName -notmatch
        '^[^_]+_(?:FULL|(?:RANGE|MODIFIED)_\d{8}_\d{8})_(?<GeneratedUtc>\d{8}T\d{6}Z)_(?<PackageID>[a-f0-9]{32})$')
    {
        throw "CSV filename does not match the SalesJack package contract: $($csvFile.Name)"
    }

    [void]$generatedTimestamps.Add($Matches.GeneratedUtc)
    [void]$packageIDs.Add($Matches.PackageID)
}

if ($generatedTimestamps.Count -ne 1 -or $packageIDs.Count -ne 1)
{
    throw 'Every CSV in the package must share one GeneratedUTC value and one PackageID.'
}

$unexpectedFiles = @(
    Get-ChildItem -LiteralPath $StagingFolder -File |
        Where-Object {
            $_.Name -notlike '*.csv' -and
            $_.Name -notlike '*.csv.HASH'
        }
)

if ($unexpectedFiles.Count -gt 0)
{
    throw "The staging folder contains $($unexpectedFiles.Count) unsupported file(s)."
}

$hashFiles = New-Object System.Collections.Generic.List[System.IO.FileInfo]
$ascii = [System.Text.Encoding]::ASCII

foreach ($csvFile in $csvFiles)
{
    $hashValue = (
        Get-FileHash -LiteralPath $csvFile.FullName -Algorithm SHA256
    ).Hash.ToLowerInvariant()

    $hashPath = $csvFile.FullName + '.HASH'

    if (-not (Test-Path -LiteralPath $hashPath -PathType Leaf))
    {
        [System.IO.File]::WriteAllText($hashPath, $hashValue, $ascii)
    }

    $hashFile = Get-Item -LiteralPath $hashPath

    if ($hashFile.Length -ne 64)
    {
        throw "HASH file must contain exactly 64 ASCII bytes: $hashPath"
    }

    $storedHash = (
        Get-Content -LiteralPath $hashPath -Raw
    ).Trim().ToLowerInvariant()

    if ($storedHash -ne $hashValue)
    {
        throw "Local HASH validation failed for $($csvFile.Name)."
    }

    $hashFiles.Add($hashFile)
}

$payloadFiles = @($csvFiles) + @($hashFiles.ToArray())

if ($hashFiles.Count -ne $csvFiles.Count)
{
    throw "CSV/HASH count mismatch: CSV=$($csvFiles.Count); HASH=$($hashFiles.Count)."
}

if (-not ('WinSCP.Session' -as [type]))
{
    Add-Type -Path $WinScpAssemblyPath
}

$sessionOptions = New-Object WinSCP.SessionOptions -Property @{
    Protocol = [WinSCP.Protocol]::Sftp
    HostName = $SftpHostName
    PortNumber = $SftpPortNumber
    UserName = $SftpUserName
    SshPrivateKeyPath = $SshPrivateKeyPath
    SshHostKeyFingerprint = $SshHostKeyFingerprint
}

$transferOptions = New-Object WinSCP.TransferOptions
$transferOptions.TransferMode = [WinSCP.TransferMode]::Binary

$session = New-Object WinSCP.Session
$session.SessionLogPath = $SessionLogPath
$localCompletionMarker = [System.IO.Path]::GetTempFileName()

try
{
    $session.Open($sessionOptions)

    if (-not $session.FileExists($RemoteDirectory))
    {
        [void]$session.CreateDirectory($RemoteDirectory)
    }

    if (-not $session.FileExists($RemoteStatusDirectory))
    {
        [void]$session.CreateDirectory($RemoteStatusDirectory)
    }

    $existingRemotePayloads = @(
        $session.ListDirectory($RemoteDirectory).Files |
            Where-Object { -not $_.IsDirectory }
    )

    if ($existingRemotePayloads.Count -gt 0)
    {
        throw "$RemoteDirectory already contains $($existingRemotePayloads.Count) payload file(s)."
    }

    $existingStatusFiles = @(
        $session.ListDirectory($RemoteStatusDirectory).Files |
            Where-Object { -not $_.IsDirectory }
    )

    if ($existingStatusFiles.Count -gt 0)
    {
        throw "$RemoteStatusDirectory already contains $($existingStatusFiles.Count) status file(s)."
    }

    foreach ($file in $payloadFiles)
    {
        $remoteFinal = "$RemoteDirectory/$($file.Name)"
        $remoteTemporary = $remoteFinal + '.part'

        $result = $session.PutFiles(
            $file.FullName,
            [WinSCP.RemotePath]::EscapeFileMask($remoteTemporary),
            $false,
            $transferOptions
        )
        $result.Check()

        $remoteInfo = $session.GetFileInfo($remoteTemporary)

        if ($remoteInfo.Length -ne $file.Length)
        {
            throw "Remote size mismatch for $($file.Name): local=$($file.Length); remote=$($remoteInfo.Length)."
        }
    }

    foreach ($file in $payloadFiles)
    {
        $remoteFinal = "$RemoteDirectory/$($file.Name)"
        $remoteTemporary = $remoteFinal + '.part'
        [void]$session.MoveFile($remoteTemporary, $remoteFinal)
    }

    $remainingParts = @(
        $session.ListDirectory($RemoteDirectory).Files |
            Where-Object {
                -not $_.IsDirectory -and
                $_.Name -like '*.part'
            }
    )

    if ($remainingParts.Count -gt 0)
    {
        throw "Payload publication left $($remainingParts.Count) .part file(s)."
    }

    [System.IO.File]::WriteAllBytes($localCompletionMarker, [byte[]]@())

    $doneResult = $session.PutFiles(
        $localCompletionMarker,
        [WinSCP.RemotePath]::EscapeFileMask($RemoteCompletionTemporary),
        $false,
        $transferOptions
    )
    $doneResult.Check()

    if ($session.GetFileInfo($RemoteCompletionTemporary).Length -ne 0)
    {
        throw 'Remote completion marker is not zero bytes.'
    }

    [void]$session.MoveFile($RemoteCompletionTemporary, $RemoteCompletionMarker)

    $remotePayloads = @(
        $session.ListDirectory($RemoteDirectory).Files |
            Where-Object { -not $_.IsDirectory }
    )

    $remoteCsvCount = @($remotePayloads | Where-Object Name -like '*.csv').Count
    $remoteHashCount = @($remotePayloads | Where-Object Name -like '*.csv.HASH').Count
    $remotePartCount = @($remotePayloads | Where-Object Name -like '*.part').Count

    if ($remoteCsvCount -ne $csvFiles.Count -or
        $remoteHashCount -ne $hashFiles.Count -or
        $remotePartCount -ne 0 -or
        -not $session.FileExists($RemoteCompletionMarker))
    {
        throw 'Final remote package validation failed.'
    }

    [pscustomobject]@{
        RemoteDirectory = $RemoteDirectory
        PackageID = @($packageIDs)[0]
        GeneratedUTC = @($generatedTimestamps)[0]
        CsvCount = $remoteCsvCount
        HashCount = $remoteHashCount
        DoneCount = 1
        PartCount = $remotePartCount
        TotalPayloadFiles = $remotePayloads.Count
        SessionLog = $SessionLogPath
    } | Format-List

    Write-Host 'SALESJACK PACKAGE PUBLICATION: PASSED' -ForegroundColor Green
}
finally
{
    if (Test-Path -LiteralPath $localCompletionMarker)
    {
        Remove-Item -LiteralPath $localCompletionMarker -Force
    }

    $session.Dispose()
}
