<#
Copyright 2026 SNGC AI Labs OSS
SPDX-License-Identifier: Apache-2.0

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
#>

# =============================================================================
#  selftest.ps1 - self-test for devsetup.ps1
#
#    .\tools\selftest.ps1
#
#  Runs in a throwaway profile and state directory, so real dotfiles and saved
#  progress are never touched. Nothing is installed: install paths are only
#  exercised through -DryRun.
# =============================================================================

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
$script = Join-Path $root 'devsetup.ps1'

if (-not (Test-Path $script)) {
    Write-Host "cannot find devsetup.ps1 at $script" -ForegroundColor Red
    exit 2
}

$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("devsetup-selftest-" + [guid]::NewGuid().ToString('N'))
$fakeHome = Join-Path $sandbox 'home'
$stateDir = Join-Path $sandbox 'state'
$fakeLocalAppData = Join-Path $sandbox 'localappdata'
$fakeAppData = Join-Path $sandbox 'appdata'
New-Item -ItemType Directory -Path $fakeHome, $stateDir, $fakeLocalAppData, $fakeAppData -Force | Out-Null

# Redirect the script's idea of "home" for the whole run. LOCALAPPDATA and
# APPDATA are redirected too so PowerShell's module analysis cache cannot
# appear in the working tree when USERPROFILE points at a throwaway directory,
# and so the PATH refresh sees a directory on every platform.
$env:USERPROFILE = $fakeHome
$env:HOME = $fakeHome
$env:LOCALAPPDATA = $fakeLocalAppData
$env:APPDATA = $fakeAppData
$env:DEVSETUP_STATE_DIR = $stateDir
# The harness must not install jq from the network. The bootstrap path is
# exercised below with a fake winget shim.
$env:DEVSETUP_SKIP_JQ_INSTALL = '1'
$stateFile = Join-Path $stateDir 'state'

$script:Pass = 0
$script:Fail = 0
$script:Skip = 0

function Ok   { param($m) Write-Host "  PASS  $m" -ForegroundColor Green; $script:Pass++ }
function Bad  { param($m) Write-Host "  FAIL  $m" -ForegroundColor Red;   $script:Fail++ }
function Skip { param($m) Write-Host "  skip  $m" -ForegroundColor DarkGray; $script:Skip++ }

function Check {
    param($Name, [bool]$Condition)
    if ($Condition) { Ok $Name } else { Bad $Name }
}

function Reset-State {
    Set-Content -Path $stateFile -Value @('PHASE_0=DONE') -Encoding UTF8
}

function State-Hash {
    if (-not (Test-Path $stateFile)) { return 'missing' }
    (Get-FileHash $stateFile -Algorithm SHA256).Hash
}

function Invoke-DevSetup {
    # Takes a HASHTABLE, not a string array: splatting an array binds
    # positionally, so '-Audit' would be passed as the value of -Preset.
    param([hashtable]$Parameters)
    # Calling with & runs the script in its own scope, so its `exit` returns
    # control here and sets $LASTEXITCODE. Write-Host goes to stream 6.
    $global:LASTEXITCODE = 0
    $text = ''
    try {
        $text = (& $script @Parameters *>&1 | Out-String)
    }
    catch {
        $text = "EXCEPTION: $($_.Exception.Message)"
    }
    return [pscustomobject]@{ Code = $global:LASTEXITCODE; Out = $text }
}

Write-Host ''
Write-Host "devsetup.ps1 self-test  (Windows PowerShell $($PSVersionTable.PSVersion))"
Write-Host "sandbox: $sandbox"
Write-Host ''

# ── static ──────────────────────────────────────────────────────────────────
$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errors)
if ($errors.Count -eq 0) { Ok 'script parses without errors' }
else { Bad ("script parses without errors: " + $errors[0].Message) }

$r = Invoke-DevSetup @{ Help = $true }
Check '-Help exits 0' ($r.Code -eq 0)
Check '-Help documents phases 0-11' ($r.Out -match '0-11')
Check '-Help says -Export writes the profile' ($r.Out -match '-Export writes the requested profile')

# jq is installed before the first catalog read, even for a read-only verb.
if (-not (Get-Command jq -ErrorAction SilentlyContinue)) {
    $fakeBin = Join-Path $sandbox 'fakebin'
    New-Item -ItemType Directory -Path $fakeBin -Force | Out-Null
    $marker = Join-Path $sandbox 'jq-installed.txt'
    $fakeJq = Join-Path $fakeBin 'jq.cmd'
    Set-Content -Path (Join-Path $fakeBin 'winget.cmd') -Encoding ASCII -Value @(
        '@echo off',
        'echo ran>>"%DEVSETUP_JQ_MARKER%"',
        '> "%DEVSETUP_FAKE_BIN%\jq.cmd" echo @echo off',
        'exit /b 0'
    )
    $oldPath = $env:Path
    $env:Path = "$fakeBin;$oldPath"
    $env:DEVSETUP_JQ_MARKER = $marker
    $env:DEVSETUP_FAKE_BIN = $fakeBin
    $env:DEVSETUP_SKIP_JQ_INSTALL = '0'
    $r = Invoke-DevSetup @{ Status = $true }
    $attempted = Test-Path $marker
    $installed = Test-Path $fakeJq
    $env:Path = $oldPath
    $env:DEVSETUP_SKIP_JQ_INSTALL = '1'
    Remove-Item Env:\DEVSETUP_JQ_MARKER, Env:\DEVSETUP_FAKE_BIN -ErrorAction SilentlyContinue
    Remove-Item $fakeJq -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $fakeBin 'winget.cmd') -ErrorAction SilentlyContinue
    Check 'startup bootstraps jq before a read-only catalog read' $attempted
    Check 'startup reports the installed jq' ($installed -and $r.Out -match 'jq installed')
}
else {
    Skip 'startup jq bootstrap (jq is already installed)'
    Skip 'startup jq install report (jq is already installed)'
}

$r = Invoke-DevSetup @{ Audit = $true }
Check '-Audit runs' ($r.Code -eq 0)
Check '-Audit lists phases' ($r.Out -match 'Comfortable terminal')

# ── dry run must be inert ───────────────────────────────────────────────────
Reset-State
$before = State-Hash
$clean = $true
foreach ($preset in @('starter', 'standard', 'full', 'ai', 'custom')) {
    $r = Invoke-DevSetup @{ DryRun = $true; Yes = $true; Preset = $preset }
    if ($r.Code -ne 0) { $clean = $false }
    if ($r.Out -match 'Unhandled|ParserError|Cannot find') { $clean = $false }
}
$after = State-Hash
Check 'all five presets dry-run cleanly' $clean
Check 'dry run leaves state byte-identical' ($before -eq $after)

# ── flag order / dispatch ───────────────────────────────────────────────────
Reset-State
$r = Invoke-DevSetup @{ Phase = 4; DryRun = $true; Yes = $true }
Check '-Phase then -DryRun produces a dry run' ($r.Out -match 'dry-run')
Reset-State
$r = Invoke-DevSetup @{ DryRun = $true; Yes = $true; Phase = 4 }
Check '-DryRun then -Phase produces a dry run' ($r.Out -match 'dry-run')

# ── -Items is a real filter ─────────────────────────────────────────────────
Reset-State
$r = Invoke-DevSetup @{ Phase = 1; DryRun = $true; Yes = $true; Items = 'shell.ripgrep' }
Check '-Items selects ripgrep' ($r.Out -match 'BurntSushi\.ripgrep\.MSVC')
Check '-Items excludes starship' (-not ($r.Out -match 'Starship\.Starship'))
$r = Invoke-DevSetup @{ Phase = 1; DryRun = $true; Yes = $true; Items = 'no.such.capability' }
Check '-Items rejects an unknown capability' ($r.Code -eq 1)

# --pin and --extra change the runtime plan.
$r = Invoke-DevSetup @{ Phase = 3; DryRun = $true; Yes = $true; Items = 'lang.python'; Pin = @('lang.python=3.12') }
Check '-Pin selects a Python version' ($r.Out -match 'uv python install --default 3\.12')
$r = Invoke-DevSetup @{ Phase = 3; DryRun = $true; Yes = $true; Items = 'lang.node' }
Check 'unpinned Node resolves the latest LTS at install time' ($r.Out -match 'fnm install --lts')
Check 'unpinned Node never prints a catalog snapshot' (-not ($r.Out -match 'fnm install 26\.'))
$r = Invoke-DevSetup @{ Phase = 3; DryRun = $true; Yes = $true; Items = 'lang.python'; Extra = @('lang.python=3.12') }
Check '-Extra adds a second Python version' ($r.Out -match 'uv python install 3\.12')

# Non-interactive -Phase without -Yes must refuse.
$powershellExe = Get-Command powershell.exe -ErrorAction SilentlyContinue
if ($powershellExe) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $powershellExe.Source
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -Phase 3 -DryRun"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.StandardInput.Close()
    $out = $proc.StandardOutput.ReadToEnd() + $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    Check 'non-interactive -Phase refuses without -Yes' ($proc.ExitCode -eq 1 -and $out -match 'No terminal attached')
}
else { Skip 'powershell.exe unavailable for the non-interactive guard test' }

# ── dry-run writes ──────────────────────────────────────────────────────────
$dryProfile = Join-Path $sandbox 'dry-profile.tsv'
$r = Invoke-DevSetup @{ DryRun = $true; Export = $dryProfile }
Check '-DryRun -Export writes no profile' (-not (Test-Path $dryProfile))

Reset-State
$before = State-Hash
$r = Invoke-DevSetup @{ DryRun = $true; Reset = $true }
$after = State-Hash
Check '-DryRun -Reset leaves state byte-identical' ($before -eq $after)

$r = Invoke-DevSetup @{ Import = (Join-Path $sandbox 'no-such-profile.tsv') }
Check '-Import exits 1 for a missing profile' ($r.Code -eq 1)

# Read-only and dry-run modes must not create the state directory at all.
Remove-Item $stateDir -Recurse -Force -ErrorAction SilentlyContinue
foreach ($verb in @(@{ Audit = $true }, @{ Status = $true }, @{ DryRun = $true; Yes = $true })) {
    Invoke-DevSetup $verb | Out-Null
}
Check 'read-only and dry-run create no state directory' (-not (Test-Path $stateDir))
New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
Reset-State

# ── read-only verbs ─────────────────────────────────────────────────────────
Reset-State
$before = State-Hash
$r = Invoke-DevSetup @{ Status = $true }
$after = State-Hash
Check '-Status does not write state' ($before -eq $after)

# --Status is read-only even when the saved phase state is stale.
Set-Content -Path $stateFile -Value @('PHASE_0=DONE', 'PHASE_1=DONE') -Encoding UTF8
$before = State-Hash
$r = Invoke-DevSetup @{ Status = $true }
$after = State-Hash
Check '-Status does not queue stale phases' (-not ($r.Out -match 'queued again'))
Check '-Status leaves stale state untouched' ($before -eq $after)
Reset-State

# -- revert plan -------------------------------------------------------------
Reset-State
$before = State-Hash
$r = Invoke-DevSetup @{ RevertPlan = $true }
$after = State-Hash
Check '-RevertPlan exits 0' ($r.Code -eq 0)
Check '-RevertPlan prints a heading' ($r.Out -match 'Revert plan')
Check '-RevertPlan says nothing is removed' ($r.Out -match 'Nothing is removed')
Check '-RevertPlan leaves state byte-identical' ($before -eq $after)
Check '-RevertPlan warns without install history' ($r.Out -match 'No install history found')

# With an install-history record, a winget package prints its uninstall line.
if ($env:OS -eq 'Windows_NT') {
    $revertBin = Join-Path $sandbox 'revertbin'
    New-Item -ItemType Directory -Path $revertBin -Force | Out-Null
    Set-Content -Path (Join-Path $revertBin 'winget.cmd') -Encoding ASCII -Value @(
        '@echo off',
        'echo Name  Id  Version',
        'echo Fake  BurntSushi.ripgrep.MSVC  14.1.0',
        'echo Fake  Starship.Starship  1.0.0',
        'exit /b 0'
    )
    Set-Content -Path $stateFile -Value @('PHASE_0=DONE', 'INSTALLED_shell.ripgrep=1') -Encoding UTF8
    $oldPath = $env:Path
    $env:Path = "$revertBin;$oldPath"
    $r = Invoke-DevSetup @{ RevertPlan = $true }
    $env:Path = $oldPath
    Check '-RevertPlan prints a winget uninstall command' ($r.Out -match 'winget uninstall --id BurntSushi\.ripgrep\.MSVC --exact --accept-source-agreements')
    Check '-RevertPlan puts the tool name on its own comment line' ($r.Out -match '(?m)^\s*#\s+\S')
    Check '-RevertPlan prints the command on a line without the tool name' ($r.Out -match '(?m)^\s*winget uninstall --id BurntSushi\.ripgrep\.MSVC')
    Check '-RevertPlan lists only packages devsetup installed' (-not ($r.Out -match 'Starship\.Starship'))
    Check '-RevertPlan exits 0 with install history' ($r.Code -eq 0)
    Reset-State
}
else {
    Skip '-RevertPlan winget output (not Windows)'
    Skip '-RevertPlan install-history filter (not Windows)'
}

# ── dotfile managed block (dot-sourced internals) ───────────────────────────
$env:DEVSETUP_SOURCE_ONLY = '1'
. $script
$env:DEVSETUP_SOURCE_ONLY = '0'
$Script:DryRun = $false

# -DryRun -Update must report a rehearsal, never a completed update.
$Script:DryRun = $true
$out = (& { Write-UpdateResult -Count 2 -Failed 0 } 6>&1 | Out-String)
Check 'dry-run update prints a rehearsal message' ($out -match 'would be updated')
Check 'dry-run update never claims tools were updated' (-not ($out -match 'selected tool\(s\) updated\.'))
$Script:DryRun = $false
$out = (& { Write-UpdateResult -Count 2 -Failed 0 } 6>&1 | Out-String)
Check 'real update reports tools updated' ($out -match 'selected tool\(s\) updated\.')

# The printed commands are the contract; these run without the tools present.
$revertCmds = @(Get-RevertCommand 'shell.ripgrep' 'winget' 'BurntSushi.ripgrep.MSVC')
Check 'revert command for winget packages' ($revertCmds -contains 'winget uninstall --id BurntSushi.ripgrep.MSVC --exact --accept-source-agreements')
$revertCmds = @(Get-RevertCommand 'js.typescript' 'npm-g' 'typescript')
Check 'revert command for npm globals' ($revertCmds -contains 'npm uninstall -g typescript')
$revertCmds = @(Get-RevertCommand 'git.precommit' 'uv-tool' 'pre-commit')
Check 'revert command for uv tools' ($revertCmds -contains 'uv tool uninstall pre-commit')

# The printed plan must be copy-pasteable: name on a comment line, then a
# command-only line.
$revertOut = (& { Write-RevertEntry 'ripgrep' @('winget uninstall --id BurntSushi.ripgrep.MSVC --exact') } 6>&1 | Out-String)
$revertLines = @($revertOut -split "`r?`n" | Where-Object { $_ -ne '' })
Check 'revert entry starts with a tool name comment' ($revertLines.Count -ge 2 -and $revertLines[0] -match '^\s+# ripgrep\s*$')
Check 'revert entry puts the command on its own line' ($revertLines.Count -ge 2 -and $revertLines[1] -match '^\s+winget uninstall ' -and $revertLines[1] -notmatch '^\s+\S+\s+winget')

# The normal path and -Import share one failure decision.
$savedFailures = $Script:Failures
$savedState = $Script:State
$Script:Failures = @()
$Script:State = @{}
Check 'setup exit code is 0 with no failures' ((Get-SetupExitCode) -eq 0)
$Script:Failures = @('git.delta')
Check 'setup exit code is 1 when an item failed' ((Get-SetupExitCode) -eq 1)
$Script:Failures = @()
$Script:State = @{ 'PHASE_4' = 'FAILED' }
Check 'setup exit code is 1 when a phase failed' ((Get-SetupExitCode) -eq 1)
$Script:Failures = $savedFailures
$Script:State = $savedState

# ── post-install wiring ─────────────────────────────────────────────────────
# Shadow git, git-lfs, delta and ollama with functions, so the test writes to
# a log instead of the real Git config and never waits for a real service.
$postLog = Join-Path $sandbox 'post-install.log'
$oldPostLog = $env:FAKE_GIT_LOG
$env:FAKE_GIT_LOG = $postLog
function global:git {
    param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Rest)
    $line = ($Rest -join ' ')
    Add-Content -Path $env:FAKE_GIT_LOG -Value $line
    if ($Rest.Count -eq 3 -and $Rest[0] -eq 'config' -and $Rest[1] -eq '--global' -and $Rest[2] -eq 'core.pager') {
        $existing = @()
        if (Test-Path $env:FAKE_GIT_LOG) { $existing = @(Get-Content -Path $env:FAKE_GIT_LOG) }
        if ($existing -contains 'config --global core.pager delta') {
            Write-Output 'delta'
            $global:LASTEXITCODE = 0
            return
        }
        $global:LASTEXITCODE = 1
        return
    }
    $global:LASTEXITCODE = 0
}
function global:git-lfs { $global:LASTEXITCODE = 0 }
function global:delta { $global:LASTEXITCODE = 0 }
function global:ollama {
    param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Rest)
    Add-Content -Path $env:FAKE_GIT_LOG -Value ("ollama " + ($Rest -join ' '))
    $global:LASTEXITCODE = 0
}
try {
    $Script:DryRun = $false
    Invoke-PostInstall 'git.delta' 'delta'
    Invoke-PostInstall 'git.delta' 'delta'
    $postLines = @(Get-Content -Path $postLog)
    Check 'post-install configures delta as the git pager' (($postLines | Where-Object { $_ -eq 'config --global core.pager delta' }).Count -eq 1)
    Check 'post-install sets the delta diff filter' (($postLines | Where-Object { $_ -eq 'config --global interactive.diffFilter delta --color-only' }).Count -eq 1)
    Check 'post-install sets delta navigation' (($postLines | Where-Object { $_ -eq 'config --global delta.navigate true' }).Count -eq 1)
    Check 'post-install sets the zdiff3 conflict style' (($postLines | Where-Object { $_ -eq 'config --global merge.conflictStyle zdiff3' }).Count -eq 1)
    Check 'post-install re-checks the pager on a second run' (($postLines | Where-Object { $_ -eq 'config --global core.pager' }).Count -eq 2)

    Invoke-PostInstall 'git.lfs' 'Git LFS'
    $postLines = @(Get-Content -Path $postLog)
    Check 'post-install runs git lfs install' ([bool]($postLines | Where-Object { $_ -eq 'lfs install --skip-repo' }))

    Invoke-PostInstall 'ollama' 'Ollama'
    $postLines = @(Get-Content -Path $postLog)
    Check 'post-install asks Ollama to start' ([bool]($postLines | Where-Object { $_ -eq 'ollama list' }))

    Remove-Item $postLog -ErrorAction SilentlyContinue
    $Script:DryRun = $true
    Invoke-PostInstall 'git.delta' 'delta'
    Check 'post-install writes nothing in a dry run' (-not (Test-Path $postLog))
}
finally {
    $Script:DryRun = $false
    Remove-Item Function:\git, Function:\git-lfs, Function:\delta, Function:\ollama -ErrorAction SilentlyContinue
    if ($null -eq $oldPostLog) { Remove-Item Env:\FAKE_GIT_LOG -ErrorAction SilentlyContinue }
    else { $env:FAKE_GIT_LOG = $oldPostLog }
}

# A hard failure must still record the outcome and the log path.
$failDir = Join-Path $sandbox 'fail-state'
New-Item -ItemType Directory -Path $failDir -Force | Out-Null
Set-Content -Path (Join-Path $failDir 'state') -Value @('PHASE_0=DONE') -Encoding UTF8
$oldStateDir = $env:DEVSETUP_STATE_DIR
$env:DEVSETUP_STATE_DIR = $failDir
$env:DEVSETUP_SKIP_JQ_INSTALL = '1'
$r = Invoke-DevSetup @{ Items = 'no.such.capability'; Yes = $true }
$env:DEVSETUP_STATE_DIR = $oldStateDir
$env:DEVSETUP_SKIP_JQ_INSTALL = '1'
$failLog = Get-ChildItem (Join-Path $failDir 'setup-*.log') -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime | Select-Object -Last 1
Check 'failed run exits 1' ($r.Code -eq 1)
Check 'failed run writes a log' ($null -ne $failLog)
if ($failLog) {
    $failText = Get-Content $failLog.FullName -Raw
    Check 'failed run records failure' ($failText -match 'run ended: failed')
    Check 'failed run records the log path' ($failText -match [regex]::Escape("log path: $($failLog.FullName)"))
}
else {
    Skip 'failed run records failure (no log created)'
    Skip 'failed run records the log path (no log created)'
}

# -SelfUpdate must stop with a failure when upstream cannot be read. Run a
# throwaway copy of the script so a regression can never rewrite the real
# catalog.json.
$selfRoot = Join-Path $sandbox 'self-update'
New-Item -ItemType Directory -Path $selfRoot -Force | Out-Null
$selfCopy = Join-Path $selfRoot 'devsetup.ps1'
$selfCatalog = Join-Path $selfRoot 'catalog.json'
Copy-Item $script $selfCopy
Copy-Item (Join-Path $root 'catalog.json') $selfCatalog
$selfHashBefore = (Get-FileHash $selfCatalog -Algorithm SHA256).Hash
$selfWrapper = Join-Path $sandbox 'self-update-offline.ps1'
$selfQuoted = $selfCopy.Replace("'", "''")
Set-Content -Path $selfWrapper -Encoding UTF8 -Value @(
    "function global:Invoke-RestMethod { throw 'offline' }",
    "& '$selfQuoted' -SelfUpdate -Yes",
    'exit $LASTEXITCODE'
)
$selfExe = (Get-Process -Id $PID).Path
$selfStateDir = Join-Path $sandbox 'self-state'
$oldSelfState = $env:DEVSETUP_STATE_DIR
$env:DEVSETUP_STATE_DIR = $selfStateDir
$selfOut = (& $selfExe -NoProfile -ExecutionPolicy Bypass -File $selfWrapper 2>&1 | Out-String)
$selfCode = $LASTEXITCODE
$env:DEVSETUP_STATE_DIR = $oldSelfState
$selfHashAfter = (Get-FileHash $selfCatalog -Algorithm SHA256).Hash
Check '-SelfUpdate exits 1 when upstream cannot be fetched' ($selfCode -eq 1)
Check '-SelfUpdate reports the fetch failure' ($selfOut -match 'Could not fetch upstream version information')
Check '-SelfUpdate does not rewrite catalog.json on failure' ($selfHashBefore -eq $selfHashAfter)
$selfLog = Get-ChildItem (Join-Path $selfStateDir 'setup-*.log') -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime | Select-Object -Last 1
if ($selfLog) {
    Check '-SelfUpdate logs the failure' ((Get-Content $selfLog.FullName -Raw) -match 'run ended: self-update failed')
}
else { Skip '-SelfUpdate logs the failure (no log created)' }

$runLog = Join-Path $sandbox 'run-end.log'
Set-Content -Path $runLog -Value '' -Encoding UTF8
$Script:LogFile = $runLog
$out = (& { Write-RunLog 'test complete' } 6>&1 | Out-String)
$logText = Get-Content $runLog -Raw
Check 'run end logs the log file name' ($logText -match 'log file: run-end\.log')
Check 'run end logs the full log path' ($logText -match [regex]::Escape("log path: $runLog"))
Check 'run end prints the log name and path' ($out -match 'Log file: run-end\.log' -and $out -match [regex]::Escape("Log path: $runLog"))

$tf = Join-Path $fakeHome '.testrc'
Set-Content -Path $tf -Value 'export KEEP=1' -Encoding UTF8
Set-ManagedBlock -File $tf -Body 'BODYLINE_MARKER' | Out-Null
Set-ManagedBlock -File $tf -Body 'BODYLINE_MARKER' | Out-Null
Set-ManagedBlock -File $tf -Body 'BODYLINE_MARKER' | Out-Null
$content = Get-Content $tf
$starts = @($content | Where-Object { $_ -match '^# >>> devsetup >>>' }).Count
$ends = @($content | Where-Object { $_ -match '^# <<< devsetup <<<' }).Count
$body = @($content | Where-Object { $_ -match 'BODYLINE_MARKER' }).Count
Check 'block idempotent: one start marker' ($starts -eq 1)
Check 'block idempotent: one end marker' ($ends -eq 1)
Check 'block idempotent: body appears once' ($body -eq 1)
Check 'user content preserved' ([bool]($content | Where-Object { $_ -match 'KEEP=1' }))
Check 'backup taken before editing' ([bool](Get-ChildItem (Split-Path $tf) -Filter '.testrc.bak.*' -Force -ErrorAction SilentlyContinue))

# ── data-stack image pins ───────────────────────────────────────────────────
$Script:DryRun = $false
Invoke-DataStack | Out-Null
$dsCompose = Join-Path (Join-Path (Join-Path $env:USERPROFILE 'dev') 'data-stack') 'docker-compose.yml'
Check 'data-stack compose is written' (Test-Path $dsCompose)
$dsImages = @(Get-Content $dsCompose | Where-Object { $_ -match '^\s*image:' })
Check 'postgres is pinned to a full version' ([bool]($dsImages -match 'postgres:16\.10-alpine'))
Check 'mysql is pinned to a full version' ([bool]($dsImages -match 'mysql:8\.4\.6'))
Check 'mariadb is pinned to a full version' ([bool]($dsImages -match 'mariadb:11\.4\.14'))
Check 'redis is pinned to a full version' ([bool]($dsImages -match 'redis:7\.4\.2-alpine'))
Check 'chroma is pinned to a full version' ([bool]($dsImages -match 'chromadb/chroma:1\.0\.20'))
Check 'no data-stack image uses :latest' (-not ($dsImages -match ':latest'))
$dsUnpinned = @($dsImages | Where-Object { $_ -notmatch ':[0-9]+\.[0-9]+(\.[0-9]+)?(-[A-Za-z0-9.-]+)?\s*$' })
Check 'every data-stack image pins a version (no floating major)' ($dsUnpinned.Count -eq 0)
if ($dsUnpinned.Count -gt 0) { Write-Host "        unpinned: $($dsUnpinned -join ', ')" -ForegroundColor Yellow }

# ── import actually applies overrides ───────────────────────────────────────
$prof = Join-Path $sandbox 'profile.tsv'
Set-Content -Path $prof -Value @('capability`tselected', "lang.node22`t1", "llm.qwen`t0") -Encoding UTF8
$Script:Overrides = @{}
Invoke-ImportProfile $prof | Out-Null
Check 'import migrates old capability keys' ($Script:Overrides.ContainsKey('lang.node'))
Check 'import preserves the migrated value' ($Script:Overrides['lang.node'] -eq 1)
Check 'import records an opt-out' ($Script:Overrides['llm.qwen'] -eq 0)

# ── catalog integrity ───────────────────────────────────────────────────────
$all = @()
for ($p = 1; $p -le 11; $p++) {
    Get-Catalog $p | Out-Null
    $all += $Script:Cat
}
# The expected count comes from catalog.json, so adding an item never makes the
# self-test lie about it.
$catalogPath = Join-Path $root 'catalog.json'
$catalogData = Get-Content -Raw $catalogPath | ConvertFrom-Json
$expectedCount = 0
# Do not use $phase here: devsetup.ps1 is dot-sourced above with a typed
# [int]$Phase parameter, and a foreach over PSCustomObjects would try to bind
# each one to that Int32 variable.
foreach ($catPhase in $catalogData.phases) { $expectedCount += @($catPhase.items).Count }
Check "catalog has $expectedCount capabilities" ($all.Count -eq $expectedCount)

$postInstallCaps = @($all | Where-Object { $_.PostInstall } | ForEach-Object { $_.Capability })
foreach ($cap in @('git.delta', 'git.lfs', 'llm.ollama')) {
    Check "catalog wires post-install for $cap" ($postInstallCaps -contains $cap)
}

$unresolved = @()
foreach ($it in $all) {
    $r = Resolve-Capability $it.Capability
    if (-not $r -or $r.Count -eq 0 -or [string]::IsNullOrWhiteSpace($r[0])) {
        $unresolved += $it.Capability
    }
}
Check 'every capability has a resolution' ($unresolved.Count -eq 0)
if ($unresolved.Count -gt 0) { Write-Host "        unresolved: $($unresolved -join ', ')" -ForegroundColor Yellow }

# ── project check ───────────────────────────────────────────────────────────
$emptyDir = Join-Path $sandbox 'empty'
New-Item -ItemType Directory -Path $emptyDir -Force | Out-Null
$r = Invoke-DevSetup @{ Project = $emptyDir }
Check '-Project exits 0 for an unrecognised directory' ($r.Code -eq 0)

$proj = Join-Path $sandbox 'proj'
New-Item -ItemType Directory -Path $proj -Force | Out-Null
Set-Content -Path (Join-Path $proj 'package.json') -Value '{"name":"x"}' -Encoding UTF8
$r = Invoke-DevSetup @{ Project = $proj }
Check '-Project returns 0 or 4 for a Node project' ($r.Code -eq 0 -or $r.Code -eq 4)
Check '-Project names a requirement' ($r.Out -match 'lang\.node|ops\.|git\.')

# ── environment notes ───────────────────────────────────────────────────────
if (Get-Command winget -ErrorAction SilentlyContinue) { Ok 'winget is available' }
else { Skip 'winget not present (Phase 0 would stop, so installs cannot be exercised)' }

Write-Host ''
Write-Host ("  {0} passed, {1} failed, {2} skipped" -f $script:Pass, $script:Fail, $script:Skip)
Write-Host ''

if ($script:Fail -gt 0) { exit 1 }
exit 0
