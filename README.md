# Endpoint-Scripts

Real-world PowerShell scripts for Microsoft Intune and Windows endpoint management, built and used in production and shared here for other admins.

I'm Adam, an endpoint engineer focused on Windows automation with Intune, Entra ID, PowerShell, and Microsoft Graph. Most of my work is packaging apps, writing detection and remediation logic, and turning repetitive admin tasks into scripts that run themselves. If something here saves you an afternoon, that's exactly what it's for.

## How this repo is organized

Each app or project has its own folder, with a README that explains what it does, how to deploy it, and how detection works. Looking for something specific? Search the repo for the app name.

| Folder | What it is |
|---|---|
| [AcrobatPatchCacheRepair](AcrobatPatchCacheRepair) | Intune Remediation that fixes Acrobat update Error 1646 by restoring missing cached patches to `C:\Windows\Installer` |

## How the scripts are written

- Built for **Windows PowerShell 5.1** unless noted otherwise
- Every script starts with a header covering what it does and when it was created or modified
- Configurable values live in a `Variables` region at the top, so adapting them is quick
- Install and uninstall scripts log to `C:\ProgramData\<Org>\<Project>\<Version>\Logs\`
- Exit codes follow Intune conventions: `0` for success, `1` for failure, and MSI `3010` treated as success with a reboot warning

## Fair warning

Everything here is provided as-is, with no warranty. All environment-specific, proprietary, and confidential details have been removed and replaced with generic placeholders, so expect to adjust paths, names, and IDs for your environment. Read the comments, and test in a lab or pilot group before anything touches production.

## Questions, ideas, or fixes

Issues and pull requests are welcome. I'm always happy to talk scripting.

[LinkedIn](https://www.linkedin.com/in/alilland/)
