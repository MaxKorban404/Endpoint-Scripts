# NOTE: This script was created with the assistance of GenAI.
# Acrobat Patch Cache Repair - Remediation
# Created 20261113AL
# Model: Claude Opus 5.5
# Summary:
# - Finds Adobe Acrobat patches whose cached MSP in C:\Windows\Installer is missing
# - Downloads the matching MSP for each one from Adobe's distribution server
# - Verifies the MSP's patch GUID matches the registered patch before restoring it
# - Copies the MSP back to the exact cache path Windows Installer expects
# - Lets the next Acrobat update run (Adobe updater or your patching tool) apply the current patch normally

#region Variables
$orgName           = 'YourOrg'   # Folder name under C:\ProgramData for logs and downloads
$projectName       = 'AcrobatPatchCacheRepair'
$appVersion        = '1.0'
$logDir            = "C:\ProgramData\$orgName\$projectName\$appVersion\Logs"
$logPath           = Join-Path -Path $logDir -ChildPath 'Remediation.log'
$downloadDir       = "C:\ProgramData\$orgName\$projectName\$appVersion\Downloads"
$adobeBaseUrl      = 'https://ardownload2.adobe.com/pub/adobe/acrobat/win/AcrobatDC'
$installerUserData = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18'
$uninstallKeys     = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is many times slower with the progress bar on PS 5.1
#endregion

#region Functions
function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logEntry = "[$timestamp] [$Level] $Message"
    Add-Content -Path $logPath -Value $logEntry
}

function ConvertTo-SquishedGuid {
    # Windows Installer "squished" GUID format. The transform is its own inverse,
    # so the same function converts a GUID to squished and squished back to raw hex.
    param([string]$Guid)
    $hex   = $Guid.Trim('{}').Replace('-', '').ToUpper()
    $part1 = -join $hex.Substring(0, 8)[7..0]
    $part2 = -join $hex.Substring(8, 4)[3..0]
    $part3 = -join $hex.Substring(12, 4)[3..0]
    $rest  = for ($i = 16; $i -lt 32; $i += 2) { $hex[$i + 1]; $hex[$i] }
    return $part1 + $part2 + $part3 + (-join $rest)
}

function ConvertFrom-SquishedGuid {
    param([string]$Squished)
    $raw = ConvertTo-SquishedGuid -Guid $Squished
    return '{{{0}-{1}-{2}-{3}-{4}}}' -f $raw.Substring(0, 8), $raw.Substring(8, 4), $raw.Substring(12, 4), $raw.Substring(16, 4), $raw.Substring(20, 12)
}

function Get-AcrobatPatchCacheStatus {
    $results  = [System.Collections.Generic.List[object]]::new()
    $products = Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Adobe Acrobat*' -and $_.WindowsInstaller -eq 1 -and $_.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$' }

    foreach ($product in $products) {
        $squishedProduct = ConvertTo-SquishedGuid -Guid $product.PSChildName
        $patchKeys = Get-ChildItem -Path "$installerUserData\Products\$squishedProduct\Patches" -ErrorAction SilentlyContinue

        foreach ($patchKey in $patchKeys) {
            $patchProps   = Get-ItemProperty -Path $patchKey.PSPath
            $globalPatch  = Get-ItemProperty -Path "$installerUserData\Patches\$($patchKey.PSChildName)" -ErrorAction SilentlyContinue
            $localPackage = $globalPatch.LocalPackage
            $results.Add([PSCustomObject]@{
                ProductName  = $product.DisplayName
                ProductCode  = $product.PSChildName
                PatchName    = $patchProps.DisplayName
                PatchCode    = ConvertFrom-SquishedGuid -Squished $patchKey.PSChildName
                State        = $patchProps.State
                LocalPackage = $localPackage
                CacheExists  = [bool]($localPackage -and (Test-Path -LiteralPath $localPackage))
            })
        }
    }
    return $results
}

function Get-MspPatchGuids {
    # Summary Information property 9 of an MSP = its own patch GUID followed by the GUIDs it supersedes
    param([string]$Path)
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $summary   = $installer.GetType().InvokeMember('SummaryInformation', 'GetProperty', $null, $installer, @($Path, 0))
    $guids     = $summary.GetType().InvokeMember('Property', 'GetProperty', $null, $summary, @(9))
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($summary) | Out-Null
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($installer) | Out-Null
    return $guids
}
#endregion

#region Main
try {
    New-Item -Path $logDir -ItemType Directory -Force | Out-Null
    New-Item -Path $downloadDir -ItemType Directory -Force | Out-Null
    Write-Log "Remediation started"

    $missing = @(Get-AcrobatPatchCacheStatus | Where-Object { -not $_.CacheExists })
    if ($missing.Count -eq 0) {
        Write-Log "No missing cached Acrobat patches found, nothing to do"
        Write-Output "No missing cached Acrobat patches found"
        exit 0
    }
    Write-Log "Found $($missing.Count) missing cached patch(es)"

    foreach ($patch in $missing) {
        $downloadPath = $null
        try {
            Write-Log "Processing $($patch.PatchName) $($patch.PatchCode) for $($patch.ProductName)"

            if (-not $patch.LocalPackage) {
                throw "No LocalPackage path is registered for this patch, cannot restore"
            }
            if ($patch.ProductName -like '*Reader*') {
                throw "Standalone Acrobat Reader products are not handled by this script"
            }
            if ($patch.PatchName -notmatch '\((\d+)\.(\d+)\.(\d+)\)') {
                throw "Cannot parse a version from patch name '$($patch.PatchName)'"
            }

            # 26.002.21901 -> 2600221901, which is Adobe's folder and file naming
            $versionCode  = '{0}{1}{2}' -f $Matches[1], $Matches[2], $Matches[3]
            $filePrefix   = if ($patch.ProductName -like '*64-bit*') { 'AcrobatDCx64Upd' } else { 'AcrobatDCUpd' }
            $fileName     = "$filePrefix$versionCode.msp"
            $url          = "$adobeBaseUrl/$versionCode/$fileName"
            $downloadPath = Join-Path -Path $downloadDir -ChildPath $fileName

            Write-Log "Downloading $url"
            Invoke-WebRequest -Uri $url -OutFile $downloadPath -UseBasicParsing
            Write-Log "Downloaded $fileName ($((Get-Item -LiteralPath $downloadPath).Length) bytes)"

            # Never put a file into the Installer cache unless it is the exact registered patch
            $mspGuids = Get-MspPatchGuids -Path $downloadPath
            if ($mspGuids -notlike "$($patch.PatchCode)*") {
                throw "Patch GUID mismatch. Expected $($patch.PatchCode), MSP starts with $($mspGuids.Substring(0, [Math]::Min(38, $mspGuids.Length)))"
            }
            Write-Log "Patch GUID verified: $($patch.PatchCode)"

            Copy-Item -LiteralPath $downloadPath -Destination $patch.LocalPackage -Force
            Write-Log "Restored $fileName to $($patch.LocalPackage)"
        }
        catch {
            Write-Log "Failed for $($patch.PatchName): $($_.Exception.GetType().FullName): $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" "ERROR"
        }
        finally {
            if ($downloadPath) {
                Remove-Item -LiteralPath $downloadPath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # Re-check so the result reflects what is actually on disk now
    $stillMissing = @(Get-AcrobatPatchCacheStatus | Where-Object { -not $_.CacheExists })
    if ($stillMissing.Count -gt 0) {
        $result = "Remediation incomplete. Still missing: " + (($stillMissing | ForEach-Object { $_.PatchName }) -join '; ')
        Write-Log $result "ERROR"
        Write-Output $result
        exit 1
    }

    $result = "Remediation succeeded. Restored $($missing.Count) cached Acrobat patch(es)"
    Write-Log $result
    Write-Output $result
    exit 0
}
catch {
    $errorDetail = "Remediation failed: $($_.Exception.GetType().FullName): $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    Write-Log $errorDetail "ERROR"
    Write-Output $errorDetail
    exit 1
}
#endregion
