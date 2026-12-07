# Windows Installer Cache Cleanup

Reclaims disk space by moving orphaned .msi and .msp files out of C:\Windows\Installer on a 30-day cycle, without installing a third-party tool. It was inspired by PatchCleaner and built to run as an Intune Remediation under SYSTEM.

## Read this first

This script caused a real incident in my environment. It treated some of Adobe Acrobat's cached patch files as orphaned and moved them out of C:\Windows\Installer, and later Acrobat updates failed with Error 1646 ("Uninstallation of the update package is not supported"). The fix for affected machines is in [AcrobatPatchCacheRepair](../AcrobatPatchCacheRepair). Adobe has since been added to the exclusion list, but the reason those files looked orphaned was never confirmed. Pilot it first.

## How it works

It is deployed as an Intune Remediation with a detection and remediation pair. The remediation is scheduled daily, and the detection script only triggers it once 30 days have passed since the last cleanup.

| Script | Role |
|--------|------|
| WindowsInstallerCacheCleanup-Detection.ps1 | Reads the last cleanup date from the registry. Exit 1 if there is no date or 30+ days have passed, exit 0 otherwise. |
| WindowsInstallerCacheCleanup-Remediation.ps1 | Purges the previous cycle's cache, moves orphaned files to the cache, removes orphaned subfolders, and records the run date. |

Each remediation run works through these steps in order.

| Step | What happens |
|------|--------------|
| 1. Purge the cache | If 30+ days have passed since the last run, the files staged in the cache folder on the previous run are deleted. Skipped on the first run. |
| 2. Build the keep list | The WindowsInstaller.Installer COM object supplies the LocalPackage path of every installed product and every patch the Patches property returns. |
| 3. Move orphaned files | Any .msi or .msp in C:\Windows\Installer that isn't on the keep list is orphaned. Orphaned files whose Authenticode signer matches the exclusion list stay in place, and the rest move to the cache folder. |
| 4. Clean up subfolders | Immediate subfolders of C:\Windows\Installer are handled as shown in the next table. |
| 5. Record the run | Today's date is written to the registry, which resets the 30-day clock. |

### Subfolder handling

| Folder | Action |
|--------|--------|
| Listed in $ProtectedFolders (default: $PatchCache$) | Skipped |
| Empty | Deleted |
| {GUID} name that doesn't match an installed product | Deleted, with its contents logged first |
| {GUID} name that matches an installed product | Kept |
| Any other name with contents | Skipped and logged |

The {GUID} folders usually hold the icon used in Apps & Features and are often left behind after an uninstall.

## The 30-day cache

Orphaned files are moved to the cache folder, where they stay until the next run purges them roughly 30 days later. If something breaks in that window, the original files can be copied from the cache back to C:\Windows\Installer.

```
Run 1     No previous date, so no purge. Orphaned files move to the cache. Date written.
Days 1-29 Detection exits 0. Nothing runs.
Run 2     Cache purged (Run 1 files deleted). New orphaned files move to the cache. Date updated.
```

## Setup

1. Set $orgName in the Variables region of both scripts. It controls the registry and file paths below.
2. Add any vendors you want protected to $exclusionSigners in the remediation script.
3. In Intune, create a Remediation with both scripts and these settings:

| Setting | Value |
|---------|-------|
| Run this script using the logged-on credentials | No |
| Enforce script signature check | No |
| Run script in 64-bit PowerShell | Yes |
| Schedule | Daily |

The detection script sets the real interval, so changing it means editing $intervalDays in both scripts. To force a run, delete the LastCleanupDate registry value and the next daily detection will trigger the remediation.

## Configuration

| Variable | Script | Purpose |
|----------|--------|---------|
| $exclusionSigners | Remediation | Partial strings matched against the Authenticode signer subject of orphaned files. A match leaves the file in place. Unsigned files can't be protected this way. |
| $protectedFolders | Remediation | Subfolder names that are never touched. $PatchCache$ is included by default and should stay. |
| $intervalDays | Both | Days between cleanups. The default is 30. |

```powershell
$exclusionSigners = @(
    'Adobe'
)
```

## Files and registry

```
C:\ProgramData\<Org>\WindowsInstallerCacheCleanup\
    Cache\    Orphaned files staged until the next run
    Logs\     WindowsInstallerCacheCleanup.log

HKLM:\SOFTWARE\<Org>\WindowsInstallerCacheCleanup
    LastCleanupDate    String, yyyy-MM-dd
```

Each run logs product and patch counts, what happened to every file (moved, excluded, or failed), subfolder results, cache purge results, and a summary. The log appends across runs and isn't rotated.

## What it doesn't touch

- .mst transform files
- Files on the keep list
- Orphaned files signed by a vendor on the exclusion list
- {GUID} subfolders for installed products, non-GUID subfolders with contents, and protected folders
- Anything below the first level of subfolders

## Known limitations

- Running as SYSTEM, installs that belong to other user profiles may not enumerate fully, and their cached packages could then look orphaned.
- A cached patch from a vendor that isn't on the exclusion list will be moved if the script considers it orphaned. See "Read this first."
- Orphaned .mst files aren't cleaned up.
- The space-reclaimed figure in the summary counts only the files moved to the cache.
- The remediation exits 1 if any file or folder couldn't be handled, and records the run date either way.
