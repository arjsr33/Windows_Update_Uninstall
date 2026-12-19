# Windows Update Removal Tool

Download [uninstall_updates.bat](uninstall_updates.bat) and **double-click it**. Approve the Windows User Account Control (UAC) prompt to continue. If the script already has administrator access, it opens the menu directly. Canceling the prompt leaves your computer unchanged.

You only need the batch file. It uses Windows PowerShell 5.1 and built-in Windows servicing tools.

## Find and remove updates

1. Choose **All** with Enter, or type one or more menu numbers. For example, `2,4` shows security or optional updates. You can also filter by feature, cumulative, driver, Defender/definitions, critical, or other updates. Add `10` to show only selectable entries.
2. Enter the number of matches to show, press Enter for the newest 15, or type `A` for all matches.
3. Review the dates, KB numbers and titles. Enter one or more **numbered** rows, such as `1,3`. Use `F` to change filters or `Q` to quit.
4. Review the exact selection. Type **YES** to uninstall now. Press Enter to leave everything unchanged and handle removal later.
5. After at least one successful removal, type **Y** to restart now or press Enter to restart manually later. Save your work before restarting.

Removing updates can undo security fixes. If an uninstall fails, check the reported error. Let any pending Windows updates finish and check [Microsoft's uninstall instructions](https://support.microsoft.com/en-us/windows/deployment/updates-lifecycle/how-to-uninstall-a-windows-update).

## What the list shows

The tool reads successful installations from local Windows Update history, newest first. It skips failed installations and updates whose latest successful operation was an uninstall. Categories can overlap. It uses Windows Update metadata and English title patterns, so classification can be incomplete when metadata is missing.

- **Package** means an installed Windows servicing package matched the KB unambiguously. The tool uses [DISM with restart suppressed](https://learn.microsoft.com/en-us/powershell/module/dism/remove-windowspackage#-norestart).
- **Windows Update** means the local [Windows Update Agent](https://learn.microsoft.com/en-us/windows/win32/wua_sdk/iupdate-properties) reports the update as removable.
- **View only** means Windows lists the update as installed but the tool has no supported removal method for it. **History only** means the tool could not verify a current installation.

Windows can still refuse a removal. The tool rechecks each target before acting and reports each result. It does not perform a full Windows version rollback.

## Tests

Run `pwsh -NoProfile -File tests/uninstall_updates.tests.ps1` from the repository folder. The tests simulate the administrator prompt, console, Windows updates, package removal and restarts.
