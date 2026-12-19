# No Windows services, administrator rights or external test modules required.
$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path $PSScriptRoot) 'uninstall_updates.bat'
$parts = [IO.File]::ReadAllText($path) -split '(?m)^# PowerShell\r?$', 2
. ([scriptblock]::Create($parts[1]))

$checks = 0
function Assert($Condition, $Message) {
    if (!$Condition) { throw $Message }
    $script:checks++
}

# Simulate the console, DISM, Windows Update Agent and restart command.
$answers = [Collections.Generic.Queue[string]]::new()
$removed = [Collections.Generic.List[string]]::new()
$messages = [Collections.Generic.List[string]]::new()
$restarts = 0
function Read-Host($Prompt) { $answers.Dequeue() }
function Write-Host($Text) { $messages.Add($Text) }
function Write-Warning($Text) { $messages.Add($Text) }
function Restart-Computer { $script:restarts++ }
function New-Object($ComObject) {
    if ($ComObject -eq 'Microsoft.Update.Session') { return $session }
    if ($ComObject -ne 'Microsoft.Update.UpdateColl') { throw "Unexpected COM request $ComObject" }
    return ,([Collections.ArrayList]::new())
}
function Get-WindowsPackage([switch]$Online, $PackageName) {
    if (!$Online) { throw 'Expected an online image' }
    if (!$PackageName) { return $image }
    $image | Where-Object { $_.PackageName -eq $PackageName }
}
function Remove-WindowsPackage([switch]$Online, $PackageName, [switch]$NoRestart) {
    if (!$Online -or !$NoRestart) { throw 'Unsafe removal options' }
    $removed.Add($PackageName)
    @{ RestartNeeded = $true }
}
function EventRow($Id, $Title, $Operation = 1, $Result = 2) {
    [pscustomobject]@{
        UpdateIdentity = @{ UpdateID = $Id }
        Title = $Title
        Date = [datetime]'2025-06-01'
        ResultCode = $Result
        Operation = $Operation
    }
}
$image = @(
    @{ PackageState = 'Installed'; PackageName = 'Package_for_RollupFix~a'; Description = 'Fix for KB1234567' }
    @{ PackageState = 'Installed'; PackageName = 'Package_for_KB8765432~b' }
    @{ PackageState = 'Installed'; PackageName = 'Package_for_KB8765432~c' }
    @{ PackageState = 'Installed'; PackageName = 'Package_for_ServicingStack~x'; Description = 'Fix for KB2222222' }
    @{ PackageState = 'Superseded'; PackageName = 'Package_for_KB5555555~d' }
)
$available = @{ Identity = @{ UpdateID = 'driver'; RevisionNumber = 7 }; Type = 2; BrowseOnly = $true; IsUninstallable = $true }
$searcher = [pscustomobject]@{
    History = @(
        EventRow 'failed' 'Bad install' 1 4
        EventRow 'gone' 'Already removed' 2
        EventRow 'defs' 'Security Intelligence Update for Microsoft Defender'
        EventRow 'driver' 'Display adapter'
        EventRow 'upgrade' 'Windows 11, version 25H2'
        EventRow 'patch' 'Cumulative Security Update (KB1234567)'
        EventRow 'patch' 'Older installation'
        EventRow 'gone' 'Previous install'
        EventRow 'old' 'Preview update (KB5555555)'
    )
    Catalog = @($available, @{ Identity = @{ UpdateID = 'upgrade' }; IsUninstallable = $false })
}
$searcher | Add-Member ScriptMethod GetTotalHistoryCount { $this.History.Count }
$searcher | Add-Member ScriptMethod QueryHistory {
    param($Start, $Count)
    if ($Count -le 0 -or $Start + $Count -gt $this.History.Count) { throw 'Invalid history page' }
    $this.History[$Start..($Start + $Count - 1)]
}
$searcher | Add-Member ScriptMethod Search {
    param($Criteria)
    if ($Criteria -ne 'IsInstalled=1') { throw 'Incorrect installed filter' }
    @{ ResultCode = 2; Updates = $this.Catalog }
}
$result = [pscustomobject]@{ ResultCode = 2; HResult = 0; RebootRequired = $false }
$result | Add-Member ScriptMethod GetUpdateResult { $this }
$installer = [pscustomobject]@{ Updates = $null; IsBusy = $false }
$installer | Add-Member ScriptMethod Uninstall { $removed.Add($this.Updates[0].Identity.UpdateID); $result }
$session = [pscustomobject]@{}
$session | Add-Member ScriptMethod CreateUpdateInstaller { $installer }

foreach ($invalid in '1,3', '1,', '1,,2', '0', '-1', '1,2.1', '1,999999999999', '1&2') {
    Assert (@(Read-Numbers $invalid 2).Count -eq 0) "Accepted invalid selection $invalid"
}
Assert (((Read-Numbers '2, 1, 2' 2) -join ',') -eq '2,1') 'Incorrect deduplication'
$packages = Get-InstalledPackages
Assert ($packages.KB1234567 -eq $image[0].PackageName) 'Missing cumulative package'
Assert (!$packages.KB8765432 -and !$packages.KB2222222 -and !$packages.KB5555555) 'Unsafe package match'
$installed = Get-InstalledUpdates $searcher
$rows = @(Get-RecentUpdates $searcher $installed $packages)
Assert (($rows.Id -join ',') -eq 'defs,driver,upgrade,patch,old') 'Wrong history ordering or deduplication'
Assert ($rows[0].Types -contains 'Defender/definitions' -and !$rows[0].CanRemove) 'Definitions missing'
Assert ($rows[1].Types -contains 'Driver' -and $rows[1].Types -contains 'Optional') 'Expected overlapping types'
Assert ($rows[2].Types -contains 'Feature' -and !$rows[2].CanRemove) 'Unsupported feature upgrade selectable'
Assert ($rows[3].Types -contains 'Security' -and $rows[3].Types -contains 'Cumulative') 'Missing security rollup'
Assert (!$rows[4].CanRemove -and $rows[4].Types -contains 'Optional') 'History-only entry selectable'
$conflict = @(Get-RecentUpdates $searcher @{patch = @{KBArticleIDs = @('9988776')}} $packages)
Assert (!$conflict[3].CanRemove) 'Conflicting KB metadata should block a package match'
$localized = @{ Categories = @(@{CategoryID = '0fa1201d-4330-4fa8-8ae9-b877473b6441'}) }
Assert ((Get-UpdateTypes $localized $null) -contains 'Security') 'Missing metadata-based classification'

foreach ($value in '8','2','3','2','10','1','F','2,10','','1') { $answers.Enqueue($value) }
$selection = @(Select-Updates $searcher $installed $packages)
Assert ($answers.Count -eq 0 -and $selection[0].Id -eq 'patch') 'Empty filters, re-filter or removable-only failed'
foreach ($value in '','','Q') { $answers.Enqueue($value) }
Assert (@(Select-Updates $searcher $installed $packages).Count -eq 0) 'Quit returned a selection'

foreach ($value in '0','2','-1','1','1,2','1') { $answers.Enqueue($value) }
$selection = @(Select-Updates $searcher $installed $packages)
Assert ($answers.Count -eq 0 -and $selection.Count -eq 1 -and $selection[0].Id -eq 'patch') 'Filter, count or selection validation failed'
foreach ($value in '2,4','A','2,1,2','') { $answers.Enqueue($value) }
$selection = @(Select-Updates $searcher $installed $packages)
Assert (($selection.Id -join ',') -eq 'patch,driver') 'Combined filter or selection failed'
$code = Invoke-Removal $selection $session $searcher
Assert ($code -eq 0 -and !$removed.Count -and !$restarts) 'Defer must make no changes'

$answers.Enqueue('YES')
$answers.Enqueue('')
$code = Invoke-Removal $selection $session $searcher
Assert ($code -eq 0 -and ($removed -join ',') -eq 'Package_for_RollupFix~a,driver') 'Expected two exact removals'
Assert ($messages -contains 'Windows requires a restart to finish.' -and !$restarts) 'Lost restart requirement or restarted by default'
$removed.Clear()
$image[0].PackageState = 'UninstallPending'
$answers.Enqueue('yes')
$answers.Enqueue('y')
$code = Invoke-Removal $selection $session $searcher
Assert ($code -eq 1 -and ($removed -join ',') -eq 'driver' -and $restarts -eq 1) 'Partial failure or restart handling failed'
$available.Identity.RevisionNumber++
$removed.Clear()
$answers.Enqueue('yes')
$code = Invoke-Removal $selection $session $searcher
Assert ($code -eq 1 -and !$removed.Count -and $restarts -eq 1) 'Stale selection should fail without a restart prompt'
$available.Identity.RevisionNumber--
$result.ResultCode = 4
$answers.Enqueue('yes')
$code = Invoke-Removal @($rows[1]) $session $searcher
Assert ($code -eq 1 -and $restarts -eq 1) 'Unsuccessful WUA result treated as success'

$searcher.History = @()
Assert (@(Get-RecentUpdates $searcher @{} @{}).Count -eq 0) 'Empty history'
$searcher.History = @(1..201 | ForEach-Object { EventRow "event$_" 'Update' })
Assert (@(Get-RecentUpdates $searcher @{} @{}).Count -eq 201) 'History pagination'
$messages.Clear()
foreach ($value in '','','Q') { $answers.Enqueue($value) }
$null = Select-Updates $searcher @{} @{}
Assert (@($messages -like '*History only').Count -eq 15) 'Default display count should be 15'

# Simulate UAC without launching a real child process or touching Windows.
$launches = [Collections.Generic.List[object]]::new()
$isAdmin = $false
$cancelPrompt = $false
function Test-Administrator { $isAdmin }
function Start-Process($FilePath, $Verb, $ArgumentList) {
    $launches.Add(@{ Path = $FilePath; Verb = $Verb; Argument = $ArgumentList })
    if ($cancelPrompt) { throw 'The operation was canceled by the user.' }
}
$session | Add-Member ScriptMethod CreateUpdateSearcher { $searcher }
$searcher | Add-Member NoteProperty Online $true
$searcher.History = @()
$batch = "C:\Users\A & B's Files\uninstall_updates.bat"
Assert ((Start-UpdateTool $batch) -eq 2) 'Normal launch did not hand off to the elevated copy'
Assert ($launches.Count -eq 1 -and $launches[0].Path -eq $batch -and $launches[0].Verb -eq 'RunAs' -and
    $launches[0].Argument -eq '--elevated') 'Elevation did not preserve the path and relaunch marker'
Assert ((Start-UpdateTool $batch '--elevated') -eq 1 -and $launches.Count -eq 1) 'Unexpected second elevation prompt'
$cancelPrompt = $true
Assert ((Start-UpdateTool $batch) -eq 1 -and $messages[-1] -like '*No changes made*') 'UAC cancellation handling failed'
Assert ($launches.Count -eq 2 -and $searcher.Online) 'Unelevated launch reached the update scan'
$isAdmin = $true
Assert ((Start-UpdateTool $batch) -eq 0 -and !$searcher.Online -and $launches.Count -eq 2) 'Already elevated launch failed'
Assert ((Start-UpdateTool $batch '--elevated') -eq 0 -and $launches.Count -eq 2) 'Elevated child failed'
"Passed $checks checks."
