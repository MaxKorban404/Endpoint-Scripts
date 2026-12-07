# NOTE: This script was created with the assistance of GenAI.
# Windows Installer Cache Cleanup - Remediation Script
# Created 20260417AL
# Modified 20261207AL
# Model: Claude Opus 5.5
# Summary:
# - Enumerates installed MSI products and patches via WindowsInstaller.Installer COM
# - Moves orphaned .msi and .msp files from C:\Windows\Installer to a local Cache folder
# - Exclusion list filters orphaned files by Authenticode signer subject (Adobe by default)
# - Deletes empty subfolders and orphaned GUID subfolders (e.g. leftover EditionIcon folders)
# - On each run, checks LastCleanupDate in registry; if 30+ days have passed, purges Cache first
# - Cache acts as a 30-day safety net - files are recoverable until the next scheduled run
# - Writes LastCleanupDate to HKLM registry on completion
# - Logs all actions to C:\ProgramData\<Org>\WindowsInstallerCacheCleanup\Logs\

#Requires -RunAsAdministrator

#region Variables
$orgName     = 'YourOrg'
$projectName = 'WindowsInstallerCacheCleanup'

# Partial matches against the Authenticode SignerCertificate Subject of orphaned files.
# Files whose signer subject contains any of these strings will be excluded from the move.
# Uses Get-AuthenticodeSignature - no Shell.Application COM dependency, SYSTEM-context safe.
# Adobe is excluded because this script previously moved cached Acrobat patches,
# which caused Acrobat updates to fail with Error 1646.
$exclusionSigners = @(
    'Adobe'
)

# Folders explicitly excluded from subfolder cleanup regardless of content or GUID status
$protectedFolders = @('$PatchCache$')

$registryPath      = "HKLM:\SOFTWARE\$orgName\$projectName"
$registryValueName = 'LastCleanupDate'
$intervalDays      = 30

$cacheDir = "C:\ProgramData\$orgName\$projectName\Cache"
$logPath  = "C:\ProgramData\$orgName\$projectName\Logs\$projectName.log"
$logDir   = Split-Path -Path $logPath -Parent
#endregion Variables

#region Logging

function Write-Log {
    param(
        [string]$Message,
        [string]$Level = "INFO"
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logEntry  = "[$timestamp] [$Level] $Message"
    Add-Content -Path $logPath -Value $logEntry
    Write-Output $logEntry
}
#endregion Logging

#region Initialization

foreach ($dir in @($logDir, $cacheDir)) {
    if (-not (Test-Path -Path $dir)) {
        try {
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }
        catch {
            Write-Output "FATAL: Could not create directory at $dir. $_"
            exit 1
        }
    }
}

Write-Log "========================================================"
Write-Log "Windows Installer Cache Cleanup started"
#endregion Initialization

#region Cache Purge Check
# If 30+ days have passed since the last run, purge the Cache folder before
# proceeding. This clears out the previous month's staged files to make room
# for the new batch. If no LastCleanupDate exists yet, the purge is skipped
# and cleanup proceeds normally - the date will be written at the end.

$lastCleanupDate      = $null
$daysSinceLastCleanup = $null

try {
    if (Test-Path $registryPath) {
        $lastCleanupDate = Get-ItemProperty -Path $registryPath -Name $registryValueName -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty $registryValueName

        if ($lastCleanupDate) {
            $lastCleanupDateTime  = [DateTime]::ParseExact($lastCleanupDate, "yyyy-MM-dd", $null)
            $daysSinceLastCleanup = ([DateTime]::Now - $lastCleanupDateTime).Days
            Write-Log "Last cleanup date: $lastCleanupDate ($daysSinceLastCleanup days ago)"
        }
    }
}
catch {
    Write-Log "Could not read LastCleanupDate from registry: $_" "WARN"
}

if ($null -eq $lastCleanupDate) {
    Write-Log "No previous cleanup date found - cache purge skipped."
}
elseif ($daysSinceLastCleanup -ge $intervalDays) {
    Write-Log "$daysSinceLastCleanup days since last cleanup - purging Cache folder..."
    try {
        $cacheItems = Get-ChildItem -Path $cacheDir -Force -ErrorAction SilentlyContinue
        if ($cacheItems) {
            Remove-Item -Path "$cacheDir\*" -Recurse -Force -ErrorAction Stop
            Write-Log "Cache purged: $($cacheItems.Count) item(s) removed from $cacheDir"
        }
        else {
            Write-Log "Cache folder is already empty - nothing to purge."
        }
    }
    catch {
        Write-Log "Failed to purge cache folder: $_" "ERROR"
        # Non-fatal - proceed with cleanup even if purge fails
    }
}
else {
    Write-Log "$daysSinceLastCleanup days since last cleanup - cache purge not yet due (threshold: $intervalDays days)."
}
#endregion Cache Purge Check

#region Build Valid Package List via Windows Installer COM

Write-Log "Enumerating installed MSI products via WindowsInstaller.Installer COM..."

$Installer = $null
try {
    $Installer = New-Object -ComObject WindowsInstaller.Installer -ErrorAction Stop
}
catch {
    Write-Log "Failed to instantiate WindowsInstaller.Installer COM object. $_" "ERROR"
    exit 1
}

# Extend the COM object with InvokeMethod and GetProperty helpers
$Installer | Add-Member -Name 'InvokeMethod' -MemberType ScriptMethod -Value {
    $type       = $this.GetType()
    $index      = $args.Count - 1
    $methodargs = $args[1..$index]
    $type.InvokeMember($args[0], [System.Reflection.BindingFlags]::InvokeMethod, $null, $this, $methodargs)
}
$Installer | Add-Member -Name 'GetProperty' -MemberType ScriptMethod -Value {
    $type       = $this.GetType()
    $index      = $args.Count - 1
    $methodargs = $args[1..$index]
    $type.InvokeMember($args[0], [System.Reflection.BindingFlags]::GetProperty, $null, $this, $methodargs)
}

# Enumerate installed products (context flags: 7 = machine + user + managed)
$InstalledProducts = [System.Collections.Generic.List[PSCustomObject]]::new()
try {
    $InstallerProducts = $Installer.ProductsEx("", "", 7)
    foreach ($Product in $InstallerProducts) {
        try {
            $localPkg = $Product.InstallProperty("LocalPackage")
            if ($localPkg) {
                $InstalledProducts.Add([PSCustomObject]@{
                    ProductCode   = $Product.ProductCode()
                    LocalPackage  = $localPkg
                    ProductName   = $Product.InstallProperty("ProductName")
                    VersionString = $Product.InstallProperty("VersionString")
                })
            }
        }
        catch {
            # Some products legitimately don't have all properties - suppress and continue
        }
    }
    Write-Log "Enumerated $($InstalledProducts.Count) installed product(s)."
}
catch {
    Write-Log "Failed to enumerate installed products. $_" "ERROR"
    exit 1
}

# Enumerate installed patches
$InstalledPatches = [System.Collections.Generic.List[PSCustomObject]]::new()
try {
    $products = $Installer.GetProperty('Products')
    foreach ($productCode in $products) {
        try {
            $patches = $Installer.GetProperty('Patches', $productCode)
            if ($patches) {
                foreach ($patchCode in $patches) {
                    try {
                        $location = $Installer.GetProperty('PatchInfo', $patchCode, 'LocalPackage')
                        if ($location) {
                            $InstalledPatches.Add([PSCustomObject]@{
                                ProductCode  = $productCode
                                PatchCode    = $patchCode
                                LocalPackage = $location
                                ProductName  = $Installer.GetProperty('ProductInfo', $productCode, 'ProductName')
                            })
                        }
                    }
                    catch {
                        # Suppress per-patch errors
                    }
                }
            }
        }
        catch {
            # Suppress per-product patch errors
        }
    }
    Write-Log "Enumerated $($InstalledPatches.Count) installed patch(es)."
}
catch {
    Write-Log "Failed to enumerate installed patches. $_" "ERROR"
    exit 1
}

# Build a flat HashSet of all valid LocalPackage paths for fast O(1) lookup.
# Normalize each path to long-form to guard against 8.3 short-path variants.
$ValidPackages = [System.Collections.Generic.HashSet[string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
)
foreach ($p in ($InstalledProducts + $InstalledPatches)) {
    $raw = $p.LocalPackage
    if ($raw) {
        try   { $normalized = [System.IO.Path]::GetFullPath($raw) }
        catch { $normalized = $raw }
        [void]$ValidPackages.Add($normalized)
    }
}
Write-Log "Total valid cached package paths: $($ValidPackages.Count)"
#endregion Build Valid Package List via Windows Installer COM

#region Scan Installer Directory - Move Orphaned Files To Cache

Write-Log "Scanning $env:windir\Installer for orphaned .msi and .msp files..."

$installerFiles  = Get-ChildItem -Path "$env:windir\Installer\*" -Include "*.msi","*.msp" -File -ErrorAction SilentlyContinue
Write-Log "Total .msi/.msp files found: $($installerFiles.Count)"

$movedFiles      = [System.Collections.Generic.List[PSCustomObject]]::new()
$excludedFiles   = [System.Collections.Generic.List[PSCustomObject]]::new()
$failedFiles     = [System.Collections.Generic.List[PSCustomObject]]::new()
$totalMovedBytes = 0

foreach ($file in $installerFiles) {

    # Skip if this file is a valid cached package
    if ($ValidPackages.Contains($file.FullName)) {
        continue
    }

    # File is orphaned - check exclusion list via Authenticode signature
    $signerSubject = $null
    try {
        $sig = Get-AuthenticodeSignature -FilePath $file.FullName -ErrorAction SilentlyContinue
        if ($sig -and $sig.SignerCertificate) {
            $signerSubject = $sig.SignerCertificate.Subject
        }
    }
    catch {
        Write-Log "Could not read Authenticode signature for $($file.FullName): $_" "WARN"
    }

    # Check against exclusion signer list
    $excluded     = $false
    $excludeMatch = $null
    foreach ($signer in $exclusionSigners) {
        if ($signerSubject -like "*$signer*") {
            $excluded     = $true
            $excludeMatch = $signer
            break
        }
    }

    if ($excluded) {
        $excludedFiles.Add([PSCustomObject]@{
            FileName      = $file.FullName
            SizeMB        = [math]::Round($file.Length / 1MB, 2)
            SignerSubject = $signerSubject
            ExcludeMatch  = $excludeMatch
        })
        Write-Log "EXCLUDED: $($file.FullName) | Signer matched '$excludeMatch' | $signerSubject"
        continue
    }

    # Orphaned and not excluded - move to Cache
    try {
        Move-Item -Path $file.FullName -Destination $cacheDir -Force -ErrorAction Stop
        $totalMovedBytes += $file.Length
        Write-Log "MOVED to cache: $($file.FullName) | $([math]::Round($file.Length / 1MB, 2)) MB | Signer: $signerSubject"
        $movedFiles.Add([PSCustomObject]@{ FileName = $file.FullName; SizeMB = [math]::Round($file.Length / 1MB, 2) })
    }
    catch {
        Write-Log "FAILED to move: $($file.FullName) | $_" "ERROR"
        $failedFiles.Add([PSCustomObject]@{ FileName = $file.FullName; Error = $_.Exception.Message })
    }
}
#endregion Scan Installer Directory - Move Orphaned Files To Cache

#region Subfolder Cleanup
# Scans immediate subfolders of C:\Windows\Installer and removes:
#   1. Empty folders - removed regardless of name format
#   2. Orphaned GUID folders - name matches {GUID} format but no installed
#      product claims that GUID (typically contain only an EditionIcon file)
#
# Active GUID folders (matching an installed product) are kept.
# Non-GUID, non-empty folders are skipped - unknown purpose.
# $PatchCache$ is always skipped regardless of contents.

Write-Log "Scanning subfolders in $env:windir\Installer..."

# Build a HashSet of known product GUIDs for fast lookup
$ValidProductGuids = [System.Collections.Generic.HashSet[string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
)
foreach ($p in $InstalledProducts) {
    if ($p.ProductCode) { [void]$ValidProductGuids.Add($p.ProductCode) }
}

# Regex to identify {GUID} format folder names
$guidPattern = '^\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}$'

$subFolders          = Get-ChildItem -Path "$env:windir\Installer" -Directory -ErrorAction SilentlyContinue
$emptyFolderCount    = 0
$orphanedFolderCount = 0
$removedFolderCount  = 0

Write-Log "Total subfolders found: $($subFolders.Count)"

foreach ($folder in $subFolders) {

    if ($protectedFolders -contains $folder.Name) {
        Write-Log "SKIPPED (protected): $($folder.FullName)"
        continue
    }

    $contents = Get-ChildItem -Path $folder.FullName -Force -ErrorAction SilentlyContinue
    $isGuid   = $folder.Name -match $guidPattern
    $isOrphan = $isGuid -and (-not $ValidProductGuids.Contains($folder.Name))
    $isEmpty  = -not $contents

    if ($isEmpty) {
        $emptyFolderCount++
        try {
            Remove-Item -Path $folder.FullName -Force -ErrorAction Stop
            Write-Log "REMOVED empty folder: $($folder.FullName)"
            $removedFolderCount++
        }
        catch {
            Write-Log "FAILED to remove empty folder: $($folder.FullName) | $_" "ERROR"
            $failedFiles.Add([PSCustomObject]@{ FileName = $folder.FullName; Error = $_.Exception.Message })
        }
    }
    elseif ($isOrphan) {
        $orphanedFolderCount++
        $contentList = ($contents | ForEach-Object { $_.Name }) -join ", "
        try {
            Remove-Item -Path $folder.FullName -Recurse -Force -ErrorAction Stop
            Write-Log "REMOVED orphaned GUID folder: $($folder.FullName) | Contents were: $contentList"
            $removedFolderCount++
        }
        catch {
            Write-Log "FAILED to remove orphaned GUID folder: $($folder.FullName) | $_" "ERROR"
            $failedFiles.Add([PSCustomObject]@{ FileName = $folder.FullName; Error = $_.Exception.Message })
        }
    }
    elseif ($isGuid -and -not $isOrphan) {
        Write-Log "KEPT (active product): $($folder.FullName)"
    }
    else {
        Write-Log "SKIPPED (non-GUID, non-empty): $($folder.FullName)"
    }
}

if (($emptyFolderCount + $orphanedFolderCount) -eq 0) {
    Write-Log "No empty or orphaned subfolders found."
}
#endregion Subfolder Cleanup

#region Summary

$totalMovedMB = [math]::Round($totalMovedBytes / 1MB, 2)
$totalMovedGB = [math]::Round($totalMovedBytes / 1GB, 2)
$sizeDisplay  = if ($totalMovedBytes -ge 1GB) { "$totalMovedGB GB" } else { "$totalMovedMB MB" }

Write-Log "========================================================"
Write-Log "SUMMARY"
Write-Log "  Total files scanned    : $($installerFiles.Count)"
Write-Log "  Valid (kept)           : $($installerFiles.Count - $movedFiles.Count - $excludedFiles.Count)"
Write-Log "  Moved to cache         : $($movedFiles.Count) ($sizeDisplay)"
Write-Log "  Excluded (signer list) : $($excludedFiles.Count)"
Write-Log "  Empty subfolders       : $emptyFolderCount"
Write-Log "  Orphaned GUID folders  : $orphanedFolderCount"
Write-Log "  Folders removed        : $removedFolderCount"
Write-Log "  Failed                 : $($failedFiles.Count)"
if ($failedFiles.Count -gt 0) {
    Write-Log "  Failed items:"
    foreach ($f in $failedFiles) {
        Write-Log "    $($f.FileName) | $($f.Error)" "WARN"
    }
}

Write-Log "Windows Installer Cache Cleanup completed."
Write-Log "========================================================"
#endregion Summary

#region Registry: Write Last Run Date

$currentDate = Get-Date -Format "yyyy-MM-dd"
try {
    if (-not (Test-Path $registryPath)) {
        New-Item -Path $registryPath -Force | Out-Null
        Write-Log "Created registry path: $registryPath"
    }
    Set-ItemProperty -Path $registryPath -Name $registryValueName -Value $currentDate -Force
    Write-Log "Registry updated: $registryValueName = $currentDate"
}
catch {
    Write-Log "Failed to update registry: $_" "ERROR"
}

# Exit with failure code if any items could not be actioned
if ($failedFiles.Count -gt 0) { exit 1 } else { exit 0 }
#endregion Registry: Write Last Run Date
