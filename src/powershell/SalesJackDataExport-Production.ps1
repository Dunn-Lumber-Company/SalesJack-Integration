[CmdletBinding()]
param
(
    [ValidateSet(
        'ALL',
        'PHASE1',
        'PHASE2',
        'PHASE3',
        'PHASE4',
        'Branch',
        'Customer',
        'CustomerAddress',
        'CustomerContact',
        'CustomerType',
        'Department',
        'InvoicePackage',
        'Job',
        'OrderHeader',
        'OrderPackage',
        'OrderChildPackage',
        'OrderStatus',
        'Per',
        'Product',
        'ProductGroup',
        'ProductType',
        'PurchaseOrderHeader',
        'Region',
        'SalesAnalysis3',
        'SalesRep',
        'SaleType',
        'SellPriceProfile',
        'SellPriceRule',
        'Supplier',
        'SupplierType',
        'Users'
    )]
    [string]$ExportData = 'Job',

    [Nullable[datetime]]$RangeStart,

    [Nullable[datetime]]$RangeEndExclusive,

    [switch]$EnableSftp,

    [switch]$ArchiveAfterValidation
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$CurrentDate = Get-Date

<#
    Script:  SalesJackDataExport-Production.ps1
    Purpose: Execute the SalesJack BisTrack export, validate generated CSV files,
             optionally upload them by SFTP, and archive successful packages.

    Current release:
      - Production local-validation gate
      - Runs only on AZ-SQLW22-01
      - Supports the approved FULL_REPLACE export set for local validation
      - SFTP publication and archiving are blocked
      - Phase 1 through Phase 4 FULL_REPLACE datasets
      - Phase 5 InvoiceHeader/InvoiceLine RANGE_REPLACE package
      - Phase 6 OrderHeader FULL_REPLACE, OrderPackage manifest bundle, and OrderChildPackage child bundle
      - Phase 7 SalesAnalysis3 RANGE_REPLACE dataset
      - Streaming local validation enabled
      - SFTP and archiving blocked until the next production release gate is approved

    Change history:
      2026-08-03  Initial SalesJack vertical-slice implementation.
      2026-08-03  Explicitly dispose the CSV header reader before archiving.
      2026-08-03  Move run lock to Logs and identify source-cleanup failures.
      2026-08-03  Record the Windows execution identity in the run log.
      2026-08-18  Add generic Phase 1 CSV validation.
      2026-08-18  Add Phase 2 master datasets and streaming CSV validation.
      2026-08-18  Add Product as the isolated Phase 3 dataset.
      2026-08-18  Add PurchaseOrderHeader as the Phase 4 dataset.
      2026-08-18  Add explicit-range Invoice package support.
      2026-08-18  Add explicit modified-range Order bundle support.
      2026-08-20  Add SalesAnalysis3 range replacement with duplicate preservation.
      2026-08-25  Add RSA SFTP, SHA-256 hash files, and one folder-level completion marker.
      2026-09-02  Add production-only local validation runner and SFTP release gate.
      2026-09-03  Open production local validation from Job-only to the approved export set.
      2026-09-23  Export OrderHeader as FULL_REPLACE because InvoiceID can change without DateTimeLastModified changing.
      2026-09-23  Add OrderChildPackage so child-only nightly packages keep 27 files while OrderPackage retains parent deletion keys.
#>

# -----------------------------------------------------------------------------
# Environment configuration
# -----------------------------------------------------------------------------

$ExpectedComputerName = 'AZ-SQLW22-01'

$ActualComputerName = [Environment]::MachineName

if (-not [string]::Equals(
    $ActualComputerName,
    $ExpectedComputerName,
    [System.StringComparison]::OrdinalIgnoreCase
))
{
    throw "This production runner may execute only on $ExpectedComputerName. Current computer: $ActualComputerName"
}

$SqlServerInstance = 'AZ-SQLW22-01.dlc.dunnlumber.com'
$DatabaseName = 'btprod'
$StoredProcedureName = '[dbo].[1782SalesJackDataExport]'

$RootFolder = 'C:\Scripts\SalesJack'
$DataFolder = Join-Path $RootFolder 'Data'
$ArchiveFolder = Join-Path $DataFolder 'Archive'
$LogFolder = Join-Path $RootFolder 'Logs'
$SshFolder = Join-Path $RootFolder 'ssh'
$LockFilePath = Join-Path $LogFolder 'SalesJackDataExport-Production.lock'

$ArchiveRetentionDays = 15

# SalesJack Azure Blob Storage SFTP configuration.
# The private key is deployed separately and is never stored in this repository.
$WinScpAssemblyPath = 'C:\Program Files (x86)\WinSCP\WinSCPnet.dll'
$SftpHostName = 'salesjacksftp01.blob.core.windows.net'
$SftpPortNumber = 22
$SftpUserName = 'salesjacksftp01.dunnlumber'
$SshHostKeyFingerprint = 'ecdsa-sha2-nistp256 256 4+nbdL+SufuAtC5yOB5w54AJi0CkR1M6QyltDFhU/tU'
$SshPrivateKeyPath = Join-Path $SshFolder 'salesjack_rsa4096.ppk'
$RemoteDirectory = '/' + $CurrentDate.ToString('yyyy-MM-dd')
$RemoteStatusDirectory = $RemoteDirectory + '/.status'
$RemoteCompletionMarker = $RemoteStatusDirectory + '/.DONE'

$RunTimestamp = $CurrentDate.ToString('yyyyMMddHHmmss')
$LogFilePath = Join-Path $LogFolder ("SalesJackDataExport_Production_{0}.log" -f $CurrentDate.ToString('yyyyMMdd'))
$ArchivePath = Join-Path $ArchiveFolder ("SalesJack_Production_{0}.zip" -f $RunTimestamp)

$script:LockStream = $null
$script:ExitCode = 0

# -----------------------------------------------------------------------------
# Functions
# -----------------------------------------------------------------------------

function Write-Log
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $line = '{0} [{1}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    Add-Content -LiteralPath $LogFilePath -Value $line -Encoding UTF8
    Write-Host $line
}

function Assert-Directory
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container))
    {
        throw "Required directory does not exist: $Path"
    }
}

function Invoke-SalesJackSqlExport
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [string]$Dataset,

        [Nullable[datetime]]$PackageRangeStart,

        [Nullable[datetime]]$PackageRangeEndExclusive
    )

    if (-not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue))
    {
        throw 'Invoke-Sqlcmd is unavailable. Install or import the SqlServer PowerShell module.'
    }

    $rangeStartSql = if ($null -ne $PackageRangeStart)
    {
        "'$($PackageRangeStart.ToString('yyyy-MM-dd'))'"
    }
    else
    {
        'NULL'
    }

    $rangeEndSql = if ($null -ne $PackageRangeEndExclusive)
    {
        "'$($PackageRangeEndExclusive.ToString('yyyy-MM-dd'))'"
    }
    else
    {
        'NULL'
    }

    $query = @"
EXEC $StoredProcedureName
    @ExportData = '$Dataset',
    @IncrementalExport = 0,
    @DataExportDateFrom = NULL,
    @RangeStart = $rangeStartSql,
    @RangeEndExclusive = $rangeEndSql;
"@

    Write-Log -Level INFO -Message "Executing $StoredProcedureName for $Dataset on $SqlServerInstance/$DatabaseName."

    $results = @(
        Invoke-Sqlcmd `
            -ServerInstance $SqlServerInstance `
            -Database $DatabaseName `
            -Query $query `
            -QueryTimeout 0 `
            -ErrorAction Stop
    )

    $exportResults = @(
        $results |
            Where-Object { $null -ne $_.PSObject.Properties['DatasetName'] }
    )

    if ($exportResults.Count -eq 0)
    {
        throw "The stored procedure returned no export result for $Dataset."
    }

    return $exportResults
}

function Test-SalesJackCsv
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo]$File,

        [Parameter(Mandatory = $true)]
        [long]$ExpectedRecordCount,

        [Parameter(Mandatory = $true)]
        [string]$ExpectedHeader,

        [Parameter(Mandatory = $true)]
        [string]$PrimaryKeyColumns,

        [Parameter(Mandatory = $true)]
        [string]$DatasetName,

        [switch]$AllowDuplicateKeys
    )

    Add-Type -AssemblyName Microsoft.VisualBasic

    $parser = $null
    $actualRecordCount = [long]0
    $duplicateKeyCount = [long]0
    $seenKeys = New-Object 'System.Collections.Generic.HashSet[string]'
    $activeCount = $null
    $deletedCount = $null

    $keyColumns = @(
        $PrimaryKeyColumns.Split(',') |
            ForEach-Object { $_.Trim() } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    if ($keyColumns.Count -eq 0)
    {
        throw "$DatasetName did not return any primary-key columns."
    }

    try
    {
        $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
            $File.FullName,
            [System.Text.Encoding]::UTF8
        )
        $parser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $parser.SetDelimiters(',')
        $parser.HasFieldsEnclosedInQuotes = $true
        $parser.TrimWhiteSpace = $false

        if ($parser.EndOfData)
        {
            throw "$DatasetName CSV is empty."
        }

        [string[]]$headerFields = $parser.ReadFields()
        $actualHeader = [string]::Join(',', $headerFields)

        if ($actualHeader -ne $ExpectedHeader)
        {
            throw "$DatasetName header mismatch in $($File.Name). Expected '$ExpectedHeader'; received '$actualHeader'."
        }

        $keyIndexes = New-Object System.Collections.Generic.List[int]

        foreach ($keyColumn in $keyColumns)
        {
            $keyIndex = [Array]::IndexOf($headerFields, $keyColumn)

            if ($keyIndex -lt 0)
            {
                throw "$DatasetName CSV does not contain primary-key column $keyColumn."
            }

            $keyIndexes.Add($keyIndex)
        }

        $deletedIndex = [Array]::IndexOf($headerFields, 'Deleted')

        if ($deletedIndex -ge 0)
        {
            $activeCount = [long]0
            $deletedCount = [long]0
        }

        while (-not $parser.EndOfData)
        {
            [string[]]$fields = $parser.ReadFields()
            $actualRecordCount++

            if ($fields.Count -ne $headerFields.Count)
            {
                throw "$DatasetName row $actualRecordCount has $($fields.Count) fields; expected $($headerFields.Count)."
            }

            $keyParts = New-Object System.Collections.Generic.List[string]

            for ($keyPosition = 0; $keyPosition -lt $keyColumns.Count; $keyPosition++)
            {
                $keyValue = [string]$fields[$keyIndexes[$keyPosition]]

                if ([string]::IsNullOrWhiteSpace($keyValue))
                {
                    throw "$DatasetName row $actualRecordCount contains an empty primary-key component in column $($keyColumns[$keyPosition])."
                }

                $keyParts.Add($keyValue)
            }

            $compositeKey = [string]::Join([string][char]31, $keyParts.ToArray())

            if (-not $seenKeys.Add($compositeKey))
            {
                $duplicateKeyCount++
            }

            if ($deletedIndex -ge 0)
            {
                switch ([string]$fields[$deletedIndex])
                {
                    '0' { $activeCount++ }
                    '1' { $deletedCount++ }
                }
            }
        }
    }
    finally
    {
        if ($null -ne $parser)
        {
            $parser.Dispose()
        }
    }

    if ($actualRecordCount -ne $ExpectedRecordCount)
    {
        throw "$DatasetName row-count mismatch. SQL returned $ExpectedRecordCount; CSV contains $actualRecordCount."
    }

    if (-not $AllowDuplicateKeys.IsPresent -and $duplicateKeyCount -gt 0)
    {
        throw "$DatasetName contains $duplicateKeyCount duplicate primary-key rows."
    }

    Write-Log -Level INFO -Message (
        'Validated {0}: dataset={1}; rows={2}; distinct keys={3}; duplicate key rows={4}; active={5}; deleted={6}; bytes={7}.' -f
        $File.Name,
        $DatasetName,
        $actualRecordCount,
        $seenKeys.Count,
        $duplicateKeyCount,
        $activeCount,
        $deletedCount,
        $File.Length
    )
}

function Test-InvoicePackageRelationship
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo[]]$Files,

        [Parameter(Mandatory = $true)]
        [datetime]$PackageRangeStart,

        [Parameter(Mandatory = $true)]
        [datetime]$PackageRangeEndExclusive
    )

    $headerFile = @($Files | Where-Object Name -like 'InvoiceHeader_*.csv')
    $lineFile = @($Files | Where-Object Name -like 'InvoiceLine_*.csv')

    if ($headerFile.Count -ne 1 -or $lineFile.Count -ne 1)
    {
        throw 'InvoicePackage relationship validation requires one InvoiceHeader file and one InvoiceLine file.'
    }

    Add-Type -AssemblyName Microsoft.VisualBasic

    $invoiceIDs = New-Object 'System.Collections.Generic.HashSet[string]'
    $headerParser = $null
    $lineParser = $null
    $headerCount = [long]0
    $lineCount = [long]0
    $orphanLineCount = [long]0

    try
    {
        $headerParser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
            $headerFile[0].FullName,
            [System.Text.Encoding]::UTF8
        )
        $headerParser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $headerParser.SetDelimiters(',')
        $headerParser.HasFieldsEnclosedInQuotes = $true
        $headerParser.TrimWhiteSpace = $false

        [string[]]$headerColumns = $headerParser.ReadFields()
        $headerInvoiceIDIndex = [Array]::IndexOf($headerColumns, 'InvoiceID')
        $invoiceDateIndex = [Array]::IndexOf($headerColumns, 'InvoiceDate')

        if ($headerInvoiceIDIndex -lt 0 -or $invoiceDateIndex -lt 0)
        {
            throw 'InvoiceHeader package file is missing InvoiceID or InvoiceDate.'
        }

        while (-not $headerParser.EndOfData)
        {
            [string[]]$fields = $headerParser.ReadFields()
            $headerCount++

            $invoiceID = [string]$fields[$headerInvoiceIDIndex]
            $invoiceDateText = [string]$fields[$invoiceDateIndex]
            $invoiceDate = [datetime]::MinValue

            if (-not [datetime]::TryParseExact(
                $invoiceDateText,
                'yyyy-MM-dd',
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None,
                [ref]$invoiceDate
            ))
            {
                throw "InvoiceHeader row $headerCount contains invalid InvoiceDate '$invoiceDateText'."
            }

            if ($invoiceDate.Date -lt $PackageRangeStart.Date -or
                $invoiceDate.Date -ge $PackageRangeEndExclusive.Date)
            {
                throw "InvoiceHeader row $headerCount falls outside the declared package range."
            }

            [void]$invoiceIDs.Add($invoiceID)
        }

        $lineParser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
            $lineFile[0].FullName,
            [System.Text.Encoding]::UTF8
        )
        $lineParser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $lineParser.SetDelimiters(',')
        $lineParser.HasFieldsEnclosedInQuotes = $true
        $lineParser.TrimWhiteSpace = $false

        [string[]]$lineColumns = $lineParser.ReadFields()
        $lineInvoiceIDIndex = [Array]::IndexOf($lineColumns, 'InvoiceID')

        if ($lineInvoiceIDIndex -lt 0)
        {
            throw 'InvoiceLine package file is missing InvoiceID.'
        }

        while (-not $lineParser.EndOfData)
        {
            [string[]]$fields = $lineParser.ReadFields()
            $lineCount++

            if (-not $invoiceIDs.Contains([string]$fields[$lineInvoiceIDIndex]))
            {
                $orphanLineCount++
            }
        }
    }
    finally
    {
        if ($null -ne $headerParser)
        {
            $headerParser.Dispose()
        }

        if ($null -ne $lineParser)
        {
            $lineParser.Dispose()
        }
    }

    if ($orphanLineCount -gt 0)
    {
        throw "InvoicePackage contains $orphanLineCount InvoiceLine rows without a staged InvoiceHeader."
    }

    Write-Log -Level INFO -Message "Validated InvoicePackage relationship: headers=$headerCount; lines=$lineCount; orphan lines=0."
}

function Test-OrderPackageRelationship
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo[]]$Files,

        [switch]$RequireHeaderManifest
    )

    $headerFile = @($Files | Where-Object Name -like 'OrderHeader_*.csv')
    $lineFile = @($Files | Where-Object Name -like 'OrderLine_*.csv')
    $priceFile = @($Files | Where-Object Name -like 'OrderLinePriceInfo_*.csv')

    if ($RequireHeaderManifest.IsPresent -and $headerFile.Count -ne 1)
    {
        throw 'OrderPackage relationship validation requires one OrderHeader manifest file.'
    }

    if (-not $RequireHeaderManifest.IsPresent -and $headerFile.Count -ne 0)
    {
        throw 'OrderChildPackage relationship validation does not expect an OrderHeader file.'
    }

    if ($lineFile.Count -ne 1 -or $priceFile.Count -ne 1)
    {
        throw 'OrderPackage relationship validation requires one OrderLine file and one OrderLinePriceInfo file.'
    }

    Add-Type -AssemblyName Microsoft.VisualBasic

    $orderIDs = New-Object 'System.Collections.Generic.HashSet[string]'
    $orderLineIDs = New-Object 'System.Collections.Generic.HashSet[string]'
    $headerParser = $null
    $lineParser = $null
    $priceParser = $null
    $headerCount = [long]0
    $lineCount = [long]0
    $priceCount = [long]0
    $orphanLineCount = [long]0
    $orphanPriceCount = [long]0

    try
    {
        if ($RequireHeaderManifest.IsPresent)
        {
            $headerParser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
                $headerFile[0].FullName,
                [System.Text.Encoding]::UTF8
            )
            $headerParser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
            $headerParser.SetDelimiters(',')
            $headerParser.HasFieldsEnclosedInQuotes = $true
            $headerParser.TrimWhiteSpace = $false

            [string[]]$headerColumns = $headerParser.ReadFields()
            $headerOrderIDIndex = [Array]::IndexOf($headerColumns, 'OrderID')

            if ($headerOrderIDIndex -lt 0)
            {
                throw 'OrderHeader manifest file is missing OrderID.'
            }

            while (-not $headerParser.EndOfData)
            {
                [string[]]$fields = $headerParser.ReadFields()
                $headerCount++
                [void]$orderIDs.Add([string]$fields[$headerOrderIDIndex])
            }
        }

        $lineParser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
            $lineFile[0].FullName,
            [System.Text.Encoding]::UTF8
        )
        $lineParser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $lineParser.SetDelimiters(',')
        $lineParser.HasFieldsEnclosedInQuotes = $true
        $lineParser.TrimWhiteSpace = $false

        [string[]]$lineColumns = $lineParser.ReadFields()
        $lineOrderIDIndex = [Array]::IndexOf($lineColumns, 'OrderID')
        $lineOrderLineIDIndex = [Array]::IndexOf($lineColumns, 'OrderLineID')

        if ($lineOrderIDIndex -lt 0 -or $lineOrderLineIDIndex -lt 0)
        {
            throw 'OrderLine package file is missing OrderID or OrderLineID.'
        }

        while (-not $lineParser.EndOfData)
        {
            [string[]]$fields = $lineParser.ReadFields()
            $lineCount++

            $orderID = [string]$fields[$lineOrderIDIndex]
            $orderLineID = [string]$fields[$lineOrderLineIDIndex]

            if ($RequireHeaderManifest.IsPresent -and -not $orderIDs.Contains($orderID))
            {
                $orphanLineCount++
            }

            [void]$orderLineIDs.Add($orderLineID)
        }

        $priceParser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
            $priceFile[0].FullName,
            [System.Text.Encoding]::UTF8
        )
        $priceParser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $priceParser.SetDelimiters(',')
        $priceParser.HasFieldsEnclosedInQuotes = $true
        $priceParser.TrimWhiteSpace = $false

        [string[]]$priceColumns = $priceParser.ReadFields()
        $priceOrderLineIDIndex = [Array]::IndexOf($priceColumns, 'OrderLineID')

        if ($priceOrderLineIDIndex -lt 0)
        {
            throw 'OrderLinePriceInfo package file is missing OrderLineID.'
        }

        while (-not $priceParser.EndOfData)
        {
            [string[]]$fields = $priceParser.ReadFields()
            $priceCount++

            if (-not $orderLineIDs.Contains([string]$fields[$priceOrderLineIDIndex]))
            {
                $orphanPriceCount++
            }
        }
    }
    finally
    {
        foreach ($parser in @($headerParser, $lineParser, $priceParser))
        {
            if ($null -ne $parser)
            {
                $parser.Dispose()
            }
        }
    }

    if ($orphanLineCount -gt 0 -or $orphanPriceCount -gt 0)
    {
        throw "OrderPackage relationship failure: orphan lines=$orphanLineCount; orphan price rows=$orphanPriceCount."
    }

    $linesWithoutPrice = $lineCount - $priceCount

    Write-Log -Level INFO -Message (
        "Validated OrderPackage relationship: header manifest rows=$headerCount; lines=$lineCount; price rows=$priceCount; " +
        "orphan lines=$orphanLineCount; orphan price rows=0; lines without price rows=$linesWithoutPrice."
    )
}

function Test-SalesAnalysis3Range
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo]$File,

        [Parameter(Mandatory = $true)]
        [datetime]$PackageRangeStart,

        [Parameter(Mandatory = $true)]
        [datetime]$PackageRangeEndExclusive
    )

    Add-Type -AssemblyName Microsoft.VisualBasic

    $parser = $null
    $recordCount = [long]0

    try
    {
        $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new(
            $File.FullName,
            [System.Text.Encoding]::UTF8
        )
        $parser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $parser.SetDelimiters(',')
        $parser.HasFieldsEnclosedInQuotes = $true
        $parser.TrimWhiteSpace = $false

        if ($parser.EndOfData)
        {
            throw 'SalesAnalysis3 CSV is empty.'
        }

        [string[]]$columns = $parser.ReadFields()
        $documentDateIndex = [Array]::IndexOf($columns, 'DocumentDate')

        if ($documentDateIndex -lt 0)
        {
            throw 'SalesAnalysis3 CSV does not contain DocumentDate.'
        }

        while (-not $parser.EndOfData)
        {
            [string[]]$fields = $parser.ReadFields()
            $recordCount++
            $documentDateText = [string]$fields[$documentDateIndex]
            $documentDate = [datetime]::MinValue

            if (-not [datetime]::TryParse(
                $documentDateText,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None,
                [ref]$documentDate
            ))
            {
                throw "SalesAnalysis3 row $recordCount contains invalid DocumentDate '$documentDateText'."
            }

            if ($documentDate -lt $PackageRangeStart.Date -or
                $documentDate -ge $PackageRangeEndExclusive.Date)
            {
                throw "SalesAnalysis3 row $recordCount falls outside the declared DocumentDate range."
            }
        }
    }
    finally
    {
        if ($null -ne $parser)
        {
            $parser.Dispose()
        }
    }

    Write-Log -Level INFO -Message (
        'Validated SalesAnalysis3 range: rows={0}; start={1}; end exclusive={2}; exact duplicate rows preserved.' -f
        $recordCount,
        $PackageRangeStart.ToString('yyyy-MM-dd'),
        $PackageRangeEndExclusive.ToString('yyyy-MM-dd')
    )
}

function New-SalesJackHashFiles
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo[]]$Files
    )

    $hashFiles = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $utf8WithoutBom = [System.Text.UTF8Encoding]::new($false)

    foreach ($file in $Files)
    {
        $hashPath = $file.FullName + '.HASH'

        if (Test-Path -LiteralPath $hashPath)
        {
            throw "Hash file already exists: $hashPath"
        }

        $hashValue = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        [System.IO.File]::WriteAllText($hashPath, $hashValue, $utf8WithoutBom)

        $hashFile = Get-Item -LiteralPath $hashPath

        if ($hashFile.Length -ne 64)
        {
            throw "Hash file must contain exactly 64 bytes: $hashPath"
        }

        $hashFiles.Add($hashFile)
        Write-Log -Level INFO -Message "Created SHA-256 hash for $($file.Name)."
    }

    return $hashFiles.ToArray()
}

function Send-SalesJackFiles
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo[]]$Files
    )

    if (-not (Test-Path -LiteralPath $WinScpAssemblyPath -PathType Leaf))
    {
        throw "WinSCP .NET assembly was not found: $WinScpAssemblyPath"
    }

    if (-not (Test-Path -LiteralPath $SshPrivateKeyPath -PathType Leaf))
    {
        throw "SalesJack SFTP private key was not found: $SshPrivateKeyPath"
    }

    if (-not ('WinSCP.Session' -as [type]))
    {
        Add-Type -Path $WinScpAssemblyPath
    }

    $session = $null
    $localCompletionMarker = Join-Path $DataFolder (".DONE_$RunTimestamp.tmp")
    $remoteCompletionTemporaryPath = $RemoteCompletionMarker + '.part'

    try
    {
        $sessionOptions = New-Object WinSCP.SessionOptions -Property @{
            Protocol = [WinSCP.Protocol]::Sftp
            HostName = $SftpHostName
            PortNumber = $SftpPortNumber
            UserName = $SftpUserName
            SshPrivateKeyPath = $SshPrivateKeyPath
            SshHostKeyFingerprint = $SshHostKeyFingerprint
        }

        $session = New-Object WinSCP.Session
        $session.SessionLogPath = Join-Path $LogFolder ("WinSCP_{0}.log" -f $RunTimestamp)
        $session.Open($sessionOptions)

        if (-not $session.FileExists($RemoteDirectory))
        {
            [void]$session.CreateDirectory($RemoteDirectory)
        }

        if (-not $session.FileExists($RemoteStatusDirectory))
        {
            [void]$session.CreateDirectory($RemoteStatusDirectory)
        }

        if ($session.FileExists($RemoteCompletionMarker) -or
            $session.FileExists($remoteCompletionTemporaryPath))
        {
            throw "The remote nightly completion marker already exists: $RemoteCompletionMarker"
        }

        $transferOptions = New-Object WinSCP.TransferOptions
        $transferOptions.TransferMode = [WinSCP.TransferMode]::Binary

        foreach ($file in $Files)
        {
            $remoteFinalPath = $RemoteDirectory.TrimEnd('/') + '/' + $file.Name
            $remoteTemporaryPath = $remoteFinalPath + '.part'

            if ($session.FileExists($remoteFinalPath) -or
                $session.FileExists($remoteTemporaryPath))
            {
                throw "Remote file already exists: $remoteFinalPath"
            }
        }

        foreach ($file in $Files)
        {
            $remoteFinalPath = $RemoteDirectory.TrimEnd('/') + '/' + $file.Name
            $remoteTemporaryPath = $remoteFinalPath + '.part'

            Write-Log -Level INFO -Message "Uploading $($file.Name) to $RemoteDirectory."

            $transferResult = $session.PutFiles(
                $file.FullName,
                [WinSCP.RemotePath]::EscapeFileMask($remoteTemporaryPath),
                $false,
                $transferOptions
            )
            $transferResult.Check()

            $remoteFile = $session.GetFileInfo($remoteTemporaryPath)

            if ($remoteFile.Length -ne $file.Length)
            {
                throw (
                    "Remote size mismatch for {0}: local={1}; remote={2}." -f
                    $file.Name,
                    $file.Length,
                    $remoteFile.Length
                )
            }
        }

        foreach ($file in $Files)
        {
            $remoteFinalPath = $RemoteDirectory.TrimEnd('/') + '/' + $file.Name
            $remoteTemporaryPath = $remoteFinalPath + '.part'

            [void]$session.MoveFile($remoteTemporaryPath, $remoteFinalPath)
            Write-Log -Level INFO -Message "Published $($file.Name) to SalesJack."
        }

        [System.IO.File]::WriteAllBytes($localCompletionMarker, [byte[]]@())

        $completionTransfer = $session.PutFiles(
            $localCompletionMarker,
            [WinSCP.RemotePath]::EscapeFileMask($remoteCompletionTemporaryPath),
            $false,
            $transferOptions
        )
        $completionTransfer.Check()

        $remoteCompletionFile = $session.GetFileInfo($remoteCompletionTemporaryPath)

        if ($remoteCompletionFile.Length -ne 0)
        {
            throw "Remote completion marker is not empty: $remoteCompletionTemporaryPath"
        }

        [void]$session.MoveFile($remoteCompletionTemporaryPath, $RemoteCompletionMarker)

        $partFiles = @(
            $session.ListDirectory($RemoteDirectory).Files |
                Where-Object {
                    -not $_.IsDirectory -and
                    $_.Name -like '*.part'
                }
        )

        if ($partFiles.Count -gt 0)
        {
            throw "Remote publication left $($partFiles.Count) temporary .part file(s)."
        }

        Write-Log -Level INFO -Message (
            "Published folder completion marker $RemoteCompletionMarker after $($Files.Count) payload file(s)."
        )
    }
    finally
    {
        if (Test-Path -LiteralPath $localCompletionMarker)
        {
            Remove-Item -LiteralPath $localCompletionMarker -Force
        }

        if ($null -ne $session)
        {
            $session.Dispose()
        }
    }
}

function Add-SalesJackArchive
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo[]]$Files
    )

    if (Test-Path -LiteralPath $ArchivePath)
    {
        throw "Archive already exists: $ArchivePath"
    }

    Compress-Archive -LiteralPath $Files.FullName -DestinationPath $ArchivePath -CompressionLevel Optimal

    if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf))
    {
        throw "Archive creation failed: $ArchivePath"
    }

    $archiveFile = Get-Item -LiteralPath $ArchivePath

    if ($archiveFile.Length -le 0)
    {
        throw "Archive is empty: $ArchivePath"
    }

    foreach ($file in $Files)
    {
        try
        {
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
        }
        catch
        {
            $runningIdentity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            throw (
                'Archive {0} was created, but source cleanup failed for {1} while running as {2}. {3}' -f
                $archiveFile.Name,
                $file.FullName,
                $runningIdentity,
                $_.Exception.Message
            )
        }
    }

    Write-Log -Level INFO -Message "Archived $($Files.Count) file(s) to $($archiveFile.Name)."

    $retentionCutoff = (Get-Date).AddDays(-$ArchiveRetentionDays)
    $expiredArchives = @(
        Get-ChildItem -LiteralPath $ArchiveFolder -Filter 'SalesJack_Production_*.zip' -File |
            Where-Object LastWriteTime -lt $retentionCutoff
    )

    foreach ($expiredArchive in $expiredArchives)
    {
        Remove-Item -LiteralPath $expiredArchive.FullName -Force
        Write-Log -Level INFO -Message "Removed expired archive $($expiredArchive.Name)."
    }
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

try
{
    if ($EnableSftp.IsPresent)
    {
        throw 'Production SFTP publication is blocked. Complete the local production validation and controlled publication release before enabling this switch.'
    }

    if ($ArchiveAfterValidation.IsPresent)
    {
        throw 'Production archiving is blocked during the local Job smoke-test release.'
    }

    Assert-Directory -Path $RootFolder
    Assert-Directory -Path $DataFolder
    Assert-Directory -Path $ArchiveFolder
    Assert-Directory -Path $LogFolder
    Assert-Directory -Path $SshFolder

    $rangePackageNames = @('InvoicePackage', 'OrderPackage', 'OrderChildPackage', 'SalesAnalysis3')

    if ($ExportData -in $rangePackageNames)
    {
        if ($null -eq $RangeStart -or $null -eq $RangeEndExclusive)
        {
            throw "$ExportData requires -RangeStart and -RangeEndExclusive."
        }

        if ($RangeStart.Date -ge $RangeEndExclusive.Date)
        {
            throw "$ExportData RangeStart must be earlier than RangeEndExclusive."
        }
    }
    elseif ($null -ne $RangeStart -or $null -ne $RangeEndExclusive)
    {
        throw 'Range parameters are supported only with InvoicePackage, OrderPackage, OrderChildPackage, or SalesAnalysis3.'
    }

    try
    {
        $script:LockStream = [System.IO.File]::Open(
            $LockFilePath,
            [System.IO.FileMode]::OpenOrCreate,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None
        )
    }
    catch [System.IO.IOException]
    {
        throw 'Another SalesJack PowerShell export is already running.'
    }

    $executionIdentity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $rangeDescription = if ($ExportData -in $rangePackageNames)
    {
        '; Range={0} to {1} exclusive' -f
            $RangeStart.ToString('yyyy-MM-dd'),
            $RangeEndExclusive.ToString('yyyy-MM-dd')
    }
    else
    {
        ''
    }

    Write-Log -Level INFO -Message "SalesJack production export started. Identity=$executionIdentity; Dataset=$ExportData$rangeDescription; SFTP=$($EnableSftp.IsPresent); Archive=$($ArchiveAfterValidation.IsPresent)."

    $exportResults = @(
        Invoke-SalesJackSqlExport `
            -Dataset $ExportData `
            -PackageRangeStart $RangeStart `
            -PackageRangeEndExclusive $RangeEndExclusive
    )

    if ($ExportData -eq 'InvoicePackage')
    {
        $returnedDatasets = @($exportResults | ForEach-Object { [string]$_.DatasetName })

        foreach ($requiredDataset in @('InvoiceHeader', 'InvoiceLine'))
        {
            if ($requiredDataset -notin $returnedDatasets)
            {
                throw "InvoicePackage did not return the required $requiredDataset file."
            }
        }

        if ($exportResults.Count -ne 2)
        {
            throw "InvoicePackage returned $($exportResults.Count) files; expected exactly 2."
        }
    }

    if ($ExportData -eq 'OrderPackage')
    {
        $returnedDatasets = @($exportResults | ForEach-Object { [string]$_.DatasetName })

        foreach ($requiredDataset in @('OrderHeader', 'OrderLine', 'OrderLinePriceInfo'))
        {
            if ($requiredDataset -notin $returnedDatasets)
            {
                throw "OrderPackage did not return the required $requiredDataset file."
            }
        }

        if ($exportResults.Count -ne 3)
        {
            throw "OrderPackage returned $($exportResults.Count) files; expected exactly 3."
        }
    }

    if ($ExportData -eq 'OrderChildPackage')
    {
        $returnedDatasets = @($exportResults | ForEach-Object { [string]$_.DatasetName })

        foreach ($requiredDataset in @('OrderLine', 'OrderLinePriceInfo'))
        {
            if ($requiredDataset -notin $returnedDatasets)
            {
                throw "OrderChildPackage did not return the required $requiredDataset file."
            }
        }

        if ($exportResults.Count -ne 2)
        {
            throw "OrderChildPackage returned $($exportResults.Count) files; expected exactly 2."
        }
    }

    if ($ExportData -eq 'SalesAnalysis3')
    {
        $returnedDatasets = @($exportResults | ForEach-Object { [string]$_.DatasetName })

        if ($exportResults.Count -ne 1 -or 'SalesAnalysis3' -notin $returnedDatasets)
        {
            throw "SalesAnalysis3 returned $($exportResults.Count) files; expected exactly one SalesAnalysis3 file."
        }
    }

    $validatedFiles = New-Object System.Collections.Generic.List[System.IO.FileInfo]

    foreach ($exportResult in $exportResults)
    {
        $outputPath = [string]$exportResult.OutputFile

        if ([string]::IsNullOrWhiteSpace($outputPath))
        {
            throw "The stored procedure returned an empty OutputFile for $($exportResult.DatasetName)."
        }

        if (-not (Test-Path -LiteralPath $outputPath -PathType Leaf))
        {
            throw "The stored procedure reported success, but the output file is missing: $outputPath"
        }

        $outputFile = Get-Item -LiteralPath $outputPath

        if ($outputFile.Length -le 0)
        {
            throw "The output file is empty: $outputPath"
        }

        $allowDuplicateKeys = ([string]$exportResult.DatasetName -eq 'SalesAnalysis3')

        Test-SalesJackCsv `
            -File $outputFile `
            -ExpectedRecordCount ([long]$exportResult.RecordCount) `
            -ExpectedHeader ([string]$exportResult.ExpectedHeader) `
            -PrimaryKeyColumns ([string]$exportResult.PrimaryKeyColumns) `
            -DatasetName ([string]$exportResult.DatasetName) `
            -AllowDuplicateKeys:$allowDuplicateKeys

        $validatedFiles.Add($outputFile)
    }

    if ($ExportData -eq 'InvoicePackage')
    {
        Test-InvoicePackageRelationship `
            -Files $validatedFiles.ToArray() `
            -PackageRangeStart $RangeStart `
            -PackageRangeEndExclusive $RangeEndExclusive
    }

    if ($ExportData -eq 'OrderPackage')
    {
        Test-OrderPackageRelationship `
            -Files $validatedFiles.ToArray() `
            -RequireHeaderManifest
    }

    if ($ExportData -eq 'OrderChildPackage')
    {
        Test-OrderPackageRelationship `
            -Files $validatedFiles.ToArray()
    }

    if ($ExportData -eq 'SalesAnalysis3')
    {
        Test-SalesAnalysis3Range `
            -File $validatedFiles[0] `
            -PackageRangeStart $RangeStart `
            -PackageRangeEndExclusive $RangeEndExclusive
    }

    if ($EnableSftp.IsPresent)
    {
        $hashFiles = @(
            New-SalesJackHashFiles -Files $validatedFiles.ToArray()
        )

        $deliveryFiles = @($validatedFiles.ToArray()) + @($hashFiles)

        Send-SalesJackFiles -Files $deliveryFiles
        Add-SalesJackArchive -Files $deliveryFiles
    }
    elseif ($ArchiveAfterValidation.IsPresent)
    {
        Add-SalesJackArchive -Files $validatedFiles.ToArray()
    }
    else
    {
        Write-Log -Level WARN -Message 'Local validation only. Files remain in the Data folder. Nothing was transmitted or archived.'
    }

    Write-Log -Level INFO -Message 'SalesJack export completed successfully.'
}
catch
{
    $script:ExitCode = 1
    $failureMessage = $_.Exception.Message

    try
    {
        Write-Log -Level ERROR -Message $failureMessage
    }
    catch
    {
        [Console]::Error.WriteLine($failureMessage)
    }
}
finally
{
    if ($null -ne $script:LockStream)
    {
        $script:LockStream.Dispose()
        $script:LockStream = $null
    }
}

exit $script:ExitCode
