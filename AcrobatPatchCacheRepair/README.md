# Acrobat Patch Cache Repair

Fixes Adobe Acrobat updates failing with Error 1646 ("Uninstallation of the update package is not supported") by restoring missing cached patch files to `C:\Windows\Installer`. Acrobat doesn't need to be uninstalled or reinstalled.

## Why the error happens

Windows Installer keeps a cached copy of every MSP patch applied to an MSI product in `C:\Windows\Installer`. If the cached copy of an earlier Acrobat patch is missing, later Acrobat updates fail with 1646. The error message suggests uninstalling, but nothing needs to be uninstalled. Windows Installer just can't find a cached file it needs.

In my case, the files went missing because of my own [Windows Installer cache cleanup remediation](../WindowsInstallerCacheCleanup), which treated some of Acrobat's cached patches as orphaned. That script now excludes Adobe-signed files.

## How it works

It is deployed as an Intune Remediation (a detection and remediation pair) running as SYSTEM.

| Script | Role |
|---|---|
| `AcrobatPatchCacheRepair-Detection.ps1` | Finds every patch registered against Adobe Acrobat MSI products and checks that each cached MSP still exists at the path Windows Installer has on record. Exit `1` if any are missing, `0` if all are present. |
| `AcrobatPatchCacheRepair-Remediation.ps1` | Downloads the matching MSP from Adobe's distribution server, confirms the patch GUID inside the file matches the registered patch, and copies it back to the exact cache path. Re-checks afterward and reports the result. |

Once the cached patch is back, the next normal Acrobat update run (Adobe's updater or your patching tool) applies the current patch.

### Details worth knowing

- Windows Installer stores product and patch codes in the registry in a "squished" GUID format. The scripts convert between that and normal GUIDs.
- The remediation reads the patch GUID from the MSP's Summary Information (property 9) and won't copy a file into the Installer cache unless it matches.
- Standalone Acrobat Reader products are skipped.
- The MSP download URL is built from the version in the patch's display name. For example, `26.002.21901` becomes `AcrobatDC/2600221901/AcrobatDCx64Upd2600221901.msp` for 64-bit.

## Setup

1. Set `$orgName` in the Variables region of both scripts. Logs go to `C:\ProgramData\<Org>\AcrobatPatchCacheRepair\<Version>\Logs\`.
2. In Intune, create a Remediation with the detection and remediation scripts. Run as SYSTEM, 64-bit PowerShell.
3. Devices need outbound access to `ardownload2.adobe.com`.
4. Pilot it on a test group first.

## Fair warning

Provided as-is, no warranty. Test in your own environment before production.
