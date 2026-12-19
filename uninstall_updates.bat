@echo off
setlocal DisableDelayedExpansion
rem Keep this a single download. Pass the path as data, including spaces and quotes.
set "UPDATE_TOOL=%~f0"
set "UPDATE_TOOL_ARG=%~1"
set "NATIVE=%SystemRoot%\System32"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "NATIVE=%SystemRoot%\Sysnative"
"%NATIVE%\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "$ErrorActionPreference = 'Stop'; $parts = [IO.File]::ReadAllText($env:UPDATE_TOOL) -split '(?m)^# PowerShell\r?$', 2; . ([scriptblock]::Create($parts[1])); exit (Start-UpdateTool $env:UPDATE_TOOL $env:UPDATE_TOOL_ARG)"
set "result=%errorlevel%"
rem The elevated copy owns the console now. Close the original without pausing.
if "%result%"=="2" exit /b 0
echo(
pause
exit /b %result%

# PowerShell
# The batch launcher loads these functions into Windows PowerShell 5.1.
function Get-UpdateTypes($Entry, $Update) {
    # WUA classification IDs work even when the display names are localized.
    $categories = $Update.Categories
    if (!$categories) { $categories = $Entry.Categories }
    $ids = foreach ($category in $categories) { $category.CategoryID }
    $title = $Entry.Title
    if ($ids -contains '0fa1201d-4330-4fa8-8ae9-b877473b6441' -or
        $title -match '\b(?<!non[- ])security (update|only|monthly)\b') { 'Security' }
    if ($ids -contains '3689bdc8-b205-4af4-8d4a-a63924c5e9d5' -or
        $ids -contains 'b54e7d24-7add-428f-8b75-90a396fa584f' -or
        $title -match '\b(feature update|feature pack|enablement package)\b|^Windows (10|11), version \d\dH\d\s*$') { 'Feature' }
    if ($Update.BrowseOnly -or $title -match '\b(optional|preview)\b') { 'Optional' }
    if ($ids -contains '28bc880e-0592-4cbf-8f95-c79b17911d5f' -or
        $title -match '\b(cumulative|rollup)\b') { 'Cumulative' }
    if ($ids -contains 'ebfc1fc5-71a4-4f7b-9aca-3b9a503104a0' -or
        $Update.Type -eq 2 -or $title -match '\b(driver|firmware)\b') { 'Driver' }
    if ($ids -contains 'e0789628-ce08-4437-be74-2495b842f43b' -or
        $title -match '\b(security intelligence|definition update|defender)\b') { 'Defender/definitions' }
    if ($ids -contains 'e6cf1350-c01b-414d-a61f-263d14d133b4' -or
        $title -match '\bcritical update\b') { 'Critical' }
}

function Get-InstalledUpdates($Searcher) {
    $result = $Searcher.Search('IsInstalled=1')
    if ($result.ResultCode -ne 2) { throw 'The installed update search was incomplete.' }
    $installed = @{}
    foreach ($update in $result.Updates) {
        $installed[$update.Identity.UpdateID] = $update
    }
    return $installed
}

function Get-PackageKB($Package) {
    # Match only top-level update packages. Never target the servicing stack.
    if ($Package.PackageName -match '^Package_for_(KB[0-9]+)~') {
        return $Matches[1].ToUpperInvariant()
    }
    if ($Package.PackageName -match '^Package_for_(RollupFix|DotNetRollup[^~]*)~') {
        # Cumulative package names contain a build number, not the KB.
        $info = Get-WindowsPackage -Online -PackageName $Package.PackageName
        $details = "$($info.Description) $($info.SupportInformation)"
        $numbers = [regex]::Matches($details, '(?i)(?:\bKB|\bkbid=|/help/)([0-9]+)\b') |
            ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        if (@($numbers).Count -eq 1) { return "KB$numbers" }
    }
}

function Get-InstalledPackages {
    $packages = @{}
    foreach ($package in (Get-WindowsPackage -Online)) {
        if ($package.PackageState -ne 'Installed') { continue }
        try { $kb = Get-PackageKB $package }
        catch {
            Write-Warning "Could not identify $($package.PackageName). $($_.Exception.Message)"
            continue
        }
        if (!$kb) { continue }
        # A KB alone cannot disambiguate two different installed packages.
        if ($packages.ContainsKey($kb)) { $packages[$kb] = $null }
        else { $packages[$kb] = $package.PackageName }
    }
    return $packages
}

function Get-RecentUpdates($Searcher, $Installed, $Packages) {
    $seen = @{}
    $count = $Searcher.GetTotalHistoryCount()
    # QueryHistory returns newest first. Only the last successful operation counts.
    for ($offset = 0; $offset -lt $count; $offset += 200) {
        $page = $Searcher.QueryHistory($offset, [Math]::Min(200, $count - $offset))
        foreach ($entry in $page) {
            if ($entry.ResultCode -ne 2 -or $entry.Operation -notin 1, 2) { continue }
            $id = $entry.UpdateIdentity.UpdateID
            if (!$id -or $seen[$id]) { continue }
            $seen[$id] = $true
            if ($entry.Operation -eq 2) { continue }

            $update = $Installed[$id]
            $types = @(Get-UpdateTypes $entry $update)
            if (!$types.Count) { $types = @('Other') }
            $title = $entry.Title -replace '[\x00-\x1f]', ' '
            # Conflicting article numbers must never select a package by KB.
            $articles = @(
                foreach ($match in [regex]::Matches($title, '(?i)\bKB[0-9]+\b')) {
                    $match.Value.ToUpperInvariant()
                }
                foreach ($number in $update.KBArticleIDs) {
                    if ($number -match '^[0-9]+$') { "KB$number" }
                }
            )
            $kbs = @($articles | Sort-Object -Unique)

            $package = $null
            if ($kbs.Count -eq 1) { $package = $Packages[$kbs[0]] }
            if ($package) {
                if ($seen[$package]) { continue }
                $seen[$package] = $true
                $status = 'Package'
            } elseif ($update.IsUninstallable) {
                $status = 'Windows Update'
            } elseif ($update) {
                $status = 'View only'
            } else {
                $status = 'History only'
            }
            [pscustomobject]@{
                Date = $entry.Date
                Title = $title
                KB = if ($kbs.Count) { $kbs -join ', ' } else { 'No KB' }
                Types = $types
                Status = $status
                CanRemove = [bool]($package -or $update.IsUninstallable)
                Package = $package
                Id = $id
                Revision = $update.Identity.RevisionNumber
            }
        }
    }
}

function Read-Numbers([string]$Text, [int]$Maximum) {
    # Reject the whole selection on any invalid input. Never evaluate typed text.
    $numbers = [Collections.Generic.List[int]]::new()
    foreach ($token in ($Text -split ',')) {
        $n = 0
        if ($token.Trim() -notmatch '^[0-9]+$' -or ![int]::TryParse($token, [ref]$n) -or
            $n -lt 1 -or $n -gt $Maximum) { return }
        $numbers.Add($n)
    }
    $numbers | Select-Object -Unique
}

function Select-Updates($Searcher, $Installed, $Packages) {
    $types = @('All', 'Security', 'Feature', 'Optional', 'Cumulative', 'Driver',
               'Defender/definitions', 'Critical', 'Other', 'Removable only')
    while ($true) {
        Write-Host "`nFilter by update type"
        for ($i = 0; $i -lt $types.Count; $i++) {
            Write-Host ('{0,2}. {1}' -f ($i + 1), $types[$i])
        }
        do {
            $answer = (Read-Host 'Choose one or more types (e.g. 2,3), Enter for all, Q to quit').Trim()
            if ($answer -eq 'q') { return }
            if (!$answer) { $answer = '1' }
            $choices = @(Read-Numbers $answer $types.Count)
            if (!$choices.Count) { Write-Host 'Enter menu numbers separated by commas.' }
        } until ($choices.Count)
        $filters = foreach ($n in $choices) { $types[$n - 1] }
        $onlyRemovable = 'Removable only' -in $filters
        $allTypes = 'All' -in $filters -or ($onlyRemovable -and $choices.Count -eq 1)
        $limit = 0
        while ($true) {
            $answer = (Read-Host 'How many recent matches? Enter for 15, A for all, Q to quit').Trim()
            if ($answer -eq 'q') { return }
            if (!$answer) { $limit = 15; break }
            if ($answer -in 'a', 'all') { $limit = [int]::MaxValue; break }
            if ($answer -match '^[0-9]+$' -and [int]::TryParse($answer, [ref]$limit) -and $limit -gt 0) { break }
            Write-Host 'Enter a positive whole number or A.'
        }

        $rows = @(Get-RecentUpdates $Searcher $Installed $Packages | Where-Object {
            $row = $_
            (!$onlyRemovable -or $row.CanRemove) -and
                ($allTypes -or ($row.Types | Where-Object { $_ -in $filters }))
        } | Select-Object -First $limit)
        if (!$rows.Count) {
            Write-Host 'No matching installations found. Choose another filter or Q to quit.'
            continue
        }

        Write-Host "`nRecent successful installations (newest first)"
        Write-Host 'Only numbered items can be selected. Windows may still decline removal.'
        $selectable = [Collections.Generic.List[object]]::new()
        foreach ($row in $rows) {
            $label = '-'
            if ($row.CanRemove) {
                $selectable.Add($row)
                $label = $selectable.Count
            }
            Write-Host ('[{0}] {1:yyyy-MM-dd HH:mm} | {2} | {3} | {4}' -f
                $label, $row.Date, ($row.Types -join ', '), $row.KB, $row.Status)
            Write-Host "    $($row.Title)"
        }
        if (!$selectable.Count) {
            Write-Host 'No selectable updates here. Try Removable only or check Windows Settings.'
            continue
        }
        while ($true) {
            $answer = (Read-Host 'Numbers to uninstall (e.g. 1,3), F to filter again, Enter or Q to exit').Trim()
            if (!$answer -or $answer -eq 'q') { return }
            if ($answer -eq 'f') { break }
            $numbers = @(Read-Numbers $answer $selectable.Count)
            if ($numbers.Count) {
                foreach ($n in $numbers) { $selectable[$n - 1] }
                return
            }
            Write-Host "Use only the displayed numbers (1-$($selectable.Count)), separated by commas."
        }
    }
}

function Remove-SelectedUpdate($Row, $Session, $Searcher) {
    # Recheck the exact target after confirmation. Do not substitute another update.
    if ($Row.Package) {
        $now = Get-WindowsPackage -Online -PackageName $Row.Package
        if ($now.PackageState -ne 'Installed' -or $now.PackageName -ne $Row.Package) {
            throw 'The selected package is no longer installed.'
        }
        $result = Remove-WindowsPackage -Online -PackageName $Row.Package -NoRestart -ErrorAction Stop
        if ($null -eq $result) { throw 'Windows returned no removal result.' }
        return $result.RestartNeeded
    }

    $update = (Get-InstalledUpdates $Searcher)[$Row.Id]
    if (!$update.IsUninstallable -or $update.Identity.RevisionNumber -ne $Row.Revision) {
        throw 'The update changed or is no longer removable.'
    }
    $collection = New-Object -ComObject Microsoft.Update.UpdateColl
    [void]$collection.Add($update)
    $installer = $Session.CreateUpdateInstaller()
    if ($installer.IsBusy -or $installer.RebootRequiredBeforeInstallation) {
        throw 'Windows Update is busy or requires a restart first.'
    }
    $installer.Updates = $collection
    $result = $installer.Uninstall()
    $item = $result.GetUpdateResult(0)
    # 0x00240007 means "already uninstalled", not a new removal.
    if ($result.ResultCode -ne 2 -or $item.ResultCode -ne 2 -or $item.HResult -eq 0x00240007) {
        throw ('Windows did not confirm removal (0x{0:X8}). Check Windows Update settings.' -f $item.HResult)
    }
    return $result.RebootRequired
}

function Invoke-Removal($Selected, $Session, $Searcher) {
    Write-Host "`nSelected for removal"
    foreach ($row in $Selected) {
        Write-Host "  $($row.Title) [$($row.KB)]"
        if ($row.Package) { Write-Host "    $($row.Package)" }
    }
    Write-Host 'Removing updates can undo security fixes. Save your work first.'
    if ((Read-Host 'Type YES to uninstall now, or press Enter to do it yourself later').Trim() -ne 'yes') {
        Write-Host 'No changes made. You can rerun this tool later.'
        return 0
    }

    $success = 0
    $restartNeeded = $false
    foreach ($row in $Selected) {
        Write-Host "`nUninstalling $($row.Title)..."
        try {
            if (Remove-SelectedUpdate $row $Session $Searcher) { $restartNeeded = $true }
            $success++
            Write-Host 'Windows accepted the removal.'
        } catch {
            Write-Warning $_.Exception.Message
        }
    }
    Write-Host "`nWindows accepted $success of $($Selected.Count) removals."
    if ($success -gt 0) {
        if ($restartNeeded) { Write-Host 'Windows requires a restart to finish.' }
        if ((Read-Host 'Restart this computer now? [y/N] Enter to restart manually later').Trim() -in 'y', 'yes') {
            Restart-Computer -ErrorAction Stop
        } else {
            Write-Host 'No restart scheduled. Restart manually when ready.'
        }
    }
    if ($success -lt $Selected.Count) { return 1 }
    return 0
}

function Test-Administrator {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Start-UpdateTool($BatchPath, $LaunchArgument) {
    Write-Host 'Windows Update Removal Tool'
    try {
        if (!(Test-Administrator)) {
            # Check the actual token on every launch. The argument only prevents a prompt loop.
            if ($LaunchArgument -eq '--elevated') {
                throw 'Windows did not grant administrator access. No changes made.'
            }
            Write-Host 'Requesting administrator access from Windows...'
            try {
                Start-Process -FilePath $BatchPath -Verb RunAs -ArgumentList '--elevated' -ErrorAction Stop
            } catch {
                throw "Could not start as administrator. No changes made. $($_.Exception.Message)"
            }
            return 2
        }
        Write-Host 'Checking local Windows Update records and installed packages. This may take a minute...'
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $searcher.Online = $false
        if (!$searcher.GetTotalHistoryCount()) {
            Write-Host 'Windows Update history is empty.'
            return 0
        }
        $installed = @{}
        $packages = @{}
        try { $installed = Get-InstalledUpdates $searcher }
        catch { Write-Warning "Could not check the local update catalog. $($_.Exception.Message)" }
        try { $packages = Get-InstalledPackages }
        catch { Write-Warning "Could not check installed packages. $($_.Exception.Message)" }

        $selected = @(Select-Updates $searcher $installed $packages)
        if (!$selected.Count) { Write-Host 'No changes made.'; return 0 }
        return Invoke-Removal $selected $session $searcher
    } catch {
        Write-Warning $_.Exception.Message
        return 1
    }
}
