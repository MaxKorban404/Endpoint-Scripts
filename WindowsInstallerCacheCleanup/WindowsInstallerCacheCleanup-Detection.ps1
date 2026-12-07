# NOTE: This script was created with the assistance of GenAI.
# Windows Installer Cache Cleanup - Detection Script
# Created 20260417AL
# Modified 20261207AL
# Model: Claude Opus 5.5
# Summary:
# - Checks HKLM registry for the date of the last Installer cleanup run
# - Triggers remediation if no date exists or 30+ days have passed
# - Exit 0 = no remediation needed (cleanup ran within the interval)
# - Exit 1 = remediation needed (no record found or interval exceeded)

#region Variables
$orgName           = 'YourOrg'
$projectName       = 'WindowsInstallerCacheCleanup'
$registryPath      = "HKLM:\SOFTWARE\$orgName\$projectName"
$registryValueName = 'LastCleanupDate'
$intervalDays      = 30
#endregion Variables

#region Read last cleanup date
$lastCleanupDate      = $null
$daysSinceLastCleanup = $null

try {
    if (Test-Path -Path $registryPath) {
        $lastCleanupDate = Get-ItemProperty -Path $registryPath -Name $registryValueName -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty $registryValueName

        if ($lastCleanupDate) {
            $lastCleanupDateTime  = [DateTime]::ParseExact($lastCleanupDate, 'yyyy-MM-dd', $null)
            $daysSinceLastCleanup = ([DateTime]::Now - $lastCleanupDateTime).Days
            Write-Output "Last cleanup: $lastCleanupDate ($daysSinceLastCleanup days ago)"
        }
    }
}
catch {
    Write-Output "Unable to read registry: $($_.Exception.Message)"
}
#endregion Read last cleanup date

#region Evaluate interval
if ($null -eq $lastCleanupDate) {
    Write-Output 'No previous cleanup recorded - remediation needed'
    exit 1
}

if ($daysSinceLastCleanup -ge $intervalDays) {
    Write-Output "Remediation needed: $daysSinceLastCleanup days since last cleanup (threshold: $intervalDays days)"
    exit 1
}

Write-Output "No remediation needed: Last cleanup was $daysSinceLastCleanup days ago (threshold: $intervalDays days)"
exit 0
#endregion Evaluate interval
