# NOTE: This script was created with the assistance of GenAI.
# Acrobat Patch Cache Repair - Detection
# Created 20261113AL
# Model: Claude Opus 5.5
# Summary:
# - Finds Adobe Acrobat MSI products and every patch registered against them
# - Checks that each patch's cached MSP still exists in C:\Windows\Installer
# - A missing cached patch makes later Acrobat updates fail with Error 1646
# - Exit 1 = cached patch missing (runs remediation), Exit 0 = compliant

#region Variables
$orgName           = 'YourOrg'   # Folder name under C:\ProgramData for logs
$projectName       = 'AcrobatPatchCacheRepair'
$appVersion        = '1.0'
$logDir            = "C:\ProgramData\$orgName\$projectName\$appVersion\Logs"
$logPath           = Join-Path -Path $logDir -ChildPath 'Detection.log'
$installerUserData = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18'
$uninstallKeys     = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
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
#endregion

#region Main
try {
    New-Item -Path $logDir -ItemType Directory -Force | Out-Null
    Write-Log "Detection started"

    $patches = Get-AcrobatPatchCacheStatus
    if ($patches.Count -eq 0) {
        Write-Log "No Adobe Acrobat MSI patches found"
        Write-Output "Compliant: no Adobe Acrobat MSI patches found"
        exit 0
    }

    foreach ($patch in $patches) {
        Write-Log "$($patch.ProductName) | $($patch.PatchName) | $($patch.PatchCode) | State=$($patch.State) | $($patch.LocalPackage) | CacheExists=$($patch.CacheExists)"
    }

    $missing = @($patches | Where-Object { -not $_.CacheExists })
    if ($missing.Count -gt 0) {
        $result = "Missing cached patch: " + (($missing | ForEach-Object { "$($_.PatchName) [$($_.LocalPackage)]" }) -join '; ')
        Write-Log $result "WARN"
        Write-Output $result
        exit 1
    }

    $result = "Compliant: $($patches.Count) Acrobat patch(es) registered, all cached"
    Write-Log $result
    Write-Output $result
    exit 0
}
catch {
    $errorDetail = "Detection failed: $($_.Exception.GetType().FullName): $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    Write-Log $errorDetail "ERROR"
    Write-Output $errorDetail
    exit 1
}
#endregion
