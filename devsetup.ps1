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
#  devsetup.ps1  -  one interactive setup for a Windows developer machine
#  Windows 10 / 11 - PowerShell 5.1+                                    v1.0.1
#
#  This is the Windows twin of devsetup.sh. Same screens, same phase numbers,
#  same capability keys, same state format, same profile file. Only the
#  package backend differs: winget here, Homebrew / apt elsewhere.
#
#  DESIGN CONTRACT - identical to devsetup.sh:
#   1. One catalog describes WHAT. One map describes HOW, for Windows.
#   2. Every item is a capability key (lang.node), never a package name.
#      That is what makes a profile written on macOS readable here.
#   3. Everything is idempotent: if the check passes, the item shows [ok].
#   4. Nothing is destroyed. The PowerShell profile is edited only inside
#      marked blocks, with a timestamped backup first.
#   5. -DryRun changes nothing at all, including saved progress.
# =============================================================================

#Requires -Version 5.1

param(
    [ValidateSet('starter','standard','full','ai','custom')]
    [string]$Preset,
    [switch]$Audit,
    [switch]$Update,
    [switch]$Status,
    [switch]$RevertPlan,
    [switch]$Verify,
    [switch]$Reset,
    [switch]$DryRun,
    [switch]$Yes,
    [int]$Phase = 0,
    [string]$Project,
    [string]$Export,
    [string]$Import,
    [switch]$Help,
    [string]$Items,
    [string[]]$Pin,
    [string[]]$Extra,
    [string]$Add,
    [string]$Source,
    [string]$Type,
    [string]$Package,
    [switch]$SelfUpdate
)

$ErrorActionPreference = 'Continue'
$Script:Version = '1.0.1'
$Script:Prog = 'devsetup.ps1'

$Script:DryRun  = [bool]$DryRun
$Script:AssumeYes = [bool]$Yes
$Script:PresetName = if ($Preset) { $Preset } else { 'standard' }
$Script:PresetGiven = [bool]$Preset
$Script:PresetLevel = 2
$Script:Failures = @()
$Script:NeedsInput = @()
$Script:Cat = @()
$Script:Overrides = @{}
$Script:ReadOnly = $false
$Script:NoWrite = $false
$Script:Sel = @()
$Script:Inst = @()
$Script:ItemFilter = @()
$Script:ItemFilterGiven = $false
$Script:Pins = @{}
$Script:PinCli = @{}
$Script:Extras = @{}
$Script:ExtraCli = @{}

# -- Output helpers ----------------------------------------------------------
# Everything written here is also appended to the run log, except in read-only
# and dry-run modes where no log file is created at all.
function Info    { param($m) Write-Host "i   $m" -ForegroundColor Cyan;   Log-Line "i  $m" }
function Success { param($m) Write-Host "OK  $m" -ForegroundColor Green;  Log-Line "OK $m" }
function Warn    { param($m) Write-Host "!   $m" -ForegroundColor Yellow; Log-Line "!  $m" }
function Fail    { param($m) Write-Host "X   $m" -ForegroundColor Red;    Log-Line "X  $m" }
function Step    { param($m) Write-Host "    $m" -ForegroundColor DarkGray; Log-Line "   $m" }
function Rule    { Write-Host ('-' * 68) -ForegroundColor DarkCyan }
function Header  { param($m) Write-Host ''; Rule; Write-Host "  $m" -ForegroundColor Cyan; Rule; Log-Line "== $m ==" }

# -- State -------------------------------------------------------------------
$Script:StateDir = if ($env:DEVSETUP_STATE_DIR) { $env:DEVSETUP_STATE_DIR } else { Join-Path $env:LOCALAPPDATA 'devsetup' }
$Script:StateFile = Join-Path $Script:StateDir 'state'
$Script:ProfileFile = Join-Path $Script:StateDir 'profile.tsv'
$Script:LogFile = Join-Path $Script:StateDir ("setup-{0}-{1}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $PID)
$Script:State = @{}
$Script:RunLogged = $false
$Script:TrackRunEnd = $false

function Write-TextFile {
    # UTF-8 by default without a BOM, because Windows PowerShell 5.1's
    # Set-Content -Encoding UTF8 writes a BOM that then leaks into state and
    # profile files read by the Bash side. The PowerShell profile itself is
    # written with a BOM, which PowerShell 5.1 needs to read non-ASCII content.
    param($Path, $Lines, [switch]$Bom)
    $dir = Split-Path $Path -Parent
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $utf8 = New-Object System.Text.UTF8Encoding([bool]$Bom)
    # LF, not CRLF: state and profile files are shared with the Bash side, and
    # a trailing CR would turn value "1" into "1\r" there.
    $text = ((@($Lines) | ForEach-Object { "$_" }) -join "`n") + "`n"
    [System.IO.File]::WriteAllText($Path, $text, $utf8)
}

function Initialize-State {
    $Script:State = @{}
    if (Test-Path $Script:StateFile) {
        foreach ($line in (Get-Content $Script:StateFile -ErrorAction SilentlyContinue)) {
            if ($line -match '^([^=]+)=(.*)$') { $Script:State[$Matches[1]] = $Matches[2] }
        }
    }
    if ($Script:DryRun -or $Script:NoWrite -or $Script:ReadOnly) {
        $Script:LogFile = $null
        return
    }
    if (-not (Test-Path $Script:StateDir)) { New-Item -ItemType Directory -Path $Script:StateDir -Force | Out-Null }
    if (-not (Test-Path $Script:StateFile)) { New-Item -ItemType File -Path $Script:StateFile -Force | Out-Null }
    if (-not (Test-Path $Script:LogFile)) { New-Item -ItemType File -Path $Script:LogFile -Force | Out-Null }
}

function Save-State {
    if ($Script:DryRun -or $Script:NoWrite -or $Script:ReadOnly) { return }
    $out = @()
    foreach ($k in $Script:State.Keys) { $out += "$k=$($Script:State[$k])" }
    Write-TextFile $Script:StateFile $out
}

function Log-Line {
    param($m)
    if (-not $Script:LogFile) { return }
    Add-Content -Path $Script:LogFile -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m)
}

# Record how the run ended and show the log file by name and full path. Called
# when setup completes and when the user quits from a phase checklist.
function Write-RunLog {
    param([string]$Reason)
    if ($Script:DryRun -or -not $Script:LogFile) {
        Write-Host '  Log:   (no log written for this run)' -ForegroundColor DarkGray
        $Script:RunLogged = $true
        return
    }
    $name = Split-Path $Script:LogFile -Leaf
    Log-Line "run ended: $Reason"
    Log-Line "log file: $name"
    Log-Line "log path: $($Script:LogFile)"
    Write-Host "  Log file: $name"
    Write-Host "  Log path: $($Script:LogFile)"
    $Script:RunLogged = $true
}

function Get-PhaseStatus { param($p) $v = $Script:State["PHASE_$p"]; if ($v) { $v } else { 'PENDING' } }

function Set-PhaseStatus {
    param($p, $v)
    if ($Script:DryRun) { return }
    if ($Script:NoWrite) { return }
    $Script:State["PHASE_$p"] = $v
    Save-State
}

function Test-Skipped {
    param($p, $cap)
    $list = $Script:State["SKIP_PHASE_$p"]
    if (-not $list) { return $false }
    return (",$list," -like "*,$cap,*")
}

function Set-Skips {
    param($p, $skips)
    if ($Script:DryRun -or $Script:NoWrite -or $Script:ReadOnly) { return }
    $Script:State["SKIP_PHASE_$p"] = $skips
    Save-State
}

# -- Catalog (catalog.json) --------------------------------------------------
# One JSON file is the source of truth for phases, items, checks and per-OS
# installers. PowerShell reads it with ConvertFrom-Json.
$Script:CatalogFile = Join-Path $PSScriptRoot 'catalog.json'
$Script:Catalog = $null
$Script:CatalogIndex = @{}
$Script:PhaseIndex = @{}

function Load-CatalogData {
    if ($Script:Catalog) { return }
    if (-not (Test-Path $Script:CatalogFile)) {
        Fail "catalog.json not found: $($Script:CatalogFile)"
        exit 1
    }
    $Script:Catalog = Get-Content -Raw $Script:CatalogFile | ConvertFrom-Json
    $Script:CatalogIndex = @{}
    $Script:PhaseIndex = @{}
    foreach ($ph in $Script:Catalog.phases) {
        $Script:PhaseIndex[[int]$ph.id] = $ph
        foreach ($it in $ph.items) { $Script:CatalogIndex[$it.capability] = $it }
    }
}

function Get-CatalogVersion {
    param($Cap, $Field)
    Load-CatalogData
    $item = $Script:CatalogIndex[$Cap]
    if (-not $item -or -not $item.version) { return '' }
    switch ($Field) {
        'default' { return $item.version.default }
        'latest'  { return $item.version.latest }
        'lts'     { return $item.version.lts }
        'stable'  { return $item.version.stable }
        'pin'     { return $item.version.pin }
        'source'  { return $item.version.source }
    }
    return ''
}

function Get-PhaseTitle {
    param($p)
    if ([int]$p -eq 0) { return 'Ready to install' }
    Load-CatalogData
    $ph = $Script:PhaseIndex[[int]$p]
    if ($ph) { return $ph.title }
    return ''
}

function Get-PhaseOutcome {
    param($p)
    if ([int]$p -eq 0) { return 'Everything below can actually install.' }
    Load-CatalogData
    $ph = $Script:PhaseIndex[[int]$p]
    if ($ph) { return $ph.outcome }
    return ''
}

function Get-Catalog {
    param($p)
    Load-CatalogData
    $Script:Cat = @()
    $ph = $Script:PhaseIndex[[int]$p]
    if (-not $ph) { return $Script:Cat }
    foreach ($it in $ph.items) {
        $check = if ($it.check_windows) { "$($it.check_windows)" } else { "$($it.check)" }
        $v = ''
        if ($it.version) {
            $v = if ($it.version.stable) { "$($it.version.stable)" } elseif ($it.version.lts) { "$($it.version.lts)" } else { "$($it.version.default)" }
        }
        if ($check -match '\{version\}') { $check = $check -replace '\{version\}', $v }
        $Script:Cat += [pscustomobject]@{
            Capability = $it.capability
            Name       = $it.name
            SizeMB     = [int]$it.size_mb
            Description = $it.description
            Tier       = "$($it.tier)"
            Check      = $check
            PostInstall = $it.post_install
        }
    }
    return $Script:Cat
}

function Resolve-Capability {
    param($cap)
    Load-CatalogData
    $it = $Script:CatalogIndex[$cap]
    if (-not $it) { return @('na','') }
    $inst = $it.install.windows
    $type = if ($inst.type) { "$($inst.type)" } else { 'na' }
    $pkg = if ($inst.package) { "$($inst.package)" } else { '' }
    $extra = if ($inst.extra) { "$($inst.extra)" } else { '' }
    $pin = Get-Pin $cap
    if ($cap -in @('lang.python', 'lang.node')) {
        # Keep the keyword: the installer resolves the newest release at run
        # time. catalog.json is only the offline fallback.
        if ($pin) { $pkg = $pin }
    }
    if ($pkg -match '\{version\}') {
        $v = if ($pin -and $pin -ne 'lts') { $pin } else { Get-CatalogVersion $cap 'stable' }
        if (-not $v) { $v = Get-CatalogVersion $cap 'default' }
        $pkg = $pkg -replace '\{version\}', "$v"
    }
    return @($type, $pkg, $extra)
}

# -- Path refresh ------------------------------------------------------------
# A winget install updates the machine/user PATH in the registry, but the
# current process keeps its old copy until it is restarted. Without this, a
# tool installed in phase 1 shows as missing in phase 2, and the next
# installer cannot find it. Merge the registry values back into this process.
function Update-SessionPath {
    # Put the tools devsetup installs first. Otherwise the Microsoft Store
    # python.exe alias can win over uv's --default shim, and `python -V` keeps
    # reporting the old interpreter.
    $parts = @(
        (Join-Path $env:APPDATA 'npm'),
        (Join-Path $env:USERPROFILE '.local\bin'),
        (Join-Path $env:USERPROFILE '.cargo\bin'),
        (Join-Path $env:USERPROFILE '.bun\bin'),
        (Join-Path $env:USERPROFILE 'go\bin')
    )
    $parts += ($env:Path -split ';')
    $parts += ([Environment]::GetEnvironmentVariable('Path','Machine') -split ';')
    $parts += ([Environment]::GetEnvironmentVariable('Path','User') -split ';')
    $env:Path = (($parts | Where-Object { $_ } | Select-Object -Unique) -join ';')
}

# fnm installs Node into its own directory and only exports it through
# `fnm env`. Calling that here makes node/npm usable in the same run, which is
# what phase 4 needs on a machine where Node did not exist before phase 3.
function Enable-NodeEnv {
    if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { return }
    try {
        $envText = (& fnm env 2>$null | Out-String)
        if ($envText) { Invoke-Expression $envText }
        & fnm use default 2>$null | Out-Null
    } catch { }
}

# -- Checks ------------------------------------------------------------------
function Expand-Path {
    param($p)
    $v = $p.Replace('~', $env:USERPROFILE)
    return [Environment]::ExpandEnvironmentVariables($v)
}

function Test-AnyCommand {
    param($Arg)
    foreach ($c in ($Arg -split '\|')) {
        if (Get-Command $c.Trim() -ErrorAction SilentlyContinue) { return $true }
    }
    return $false
}

function Test-AnyPath {
    param($Arg)
    foreach ($p in ($Arg -split '\|')) {
        if (Test-Path (Expand-Path $p.Trim())) { return $true }
    }
    return $false
}

function Get-JavaMajor {
    $exe = Get-Command java -ErrorAction SilentlyContinue
    if (-not $exe) { return '' }
    $out = & java -version 2>&1 | Select-Object -First 1
    if ("$out" -match 'version "(\d+)') { return $Matches[1] }
    return ''
}

# The versions live in catalog.json; --self-update refreshes them.
function Get-LatestPythonVersion {
    # uv's own index: follow the newest stable CPython, not the catalog
    # snapshot. Pre-releases and free-threaded builds are excluded by the
    # pattern. Without uv (or offline on its first run) the catalog is the
    # fallback.
    if (Get-Command uv -ErrorAction SilentlyContinue) {
        $v = (& uv python list --all-versions --managed-python 2>$null |
            Select-String '^cpython-(\d+\.\d+\.\d+)-(macos|linux|windows)-' |
            ForEach-Object { $_.Matches[0].Groups[1].Value } |
            Sort-Object { [version]$_ } | Select-Object -Last 1)
        if ($v) { return $v }
    }
    return (Get-CatalogVersion 'lang.python' 'latest')
}

function Test-UvPythonInstalled {
    param($Ver)
    if (-not $Ver) { return $false }
    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) { return $false }
    $list = & uv python list --only-installed --managed-python 2>$null
    $pat = [regex]::Escape($Ver)
    return [bool]($list | Select-String -Pattern "cpython-$pat([.-]|$)" -Quiet)
}

# The newest interpreter is only useful if `python` actually points at it.
# Compare the shim's location instead of running it, so the Windows Store alias
# or a missing interpreter cannot open a prompt during an audit.
function Test-UvPythonDefault {
    param($Ver)
    if (-not $Ver) { return $false }
    if (-not (Test-UvPythonInstalled $Ver)) { return $false }
    $py = Get-Command python -ErrorAction SilentlyContinue
    if (-not $py) { return $false }
    $bin = (& uv python dir --bin 2>$null | Select-Object -First 1)
    if (-not $bin) { return $false }
    return ($py.Source -ieq (Join-Path $bin 'python.exe'))
}

# Profiles written before capability keys stopped naming a version still work.
function ConvertTo-CanonicalCapability {
    param($Cap)
    switch ($Cap) {
        'lang.python312' { return 'lang.python' }
        'lang.node22'    { return 'lang.node' }
        'lang.java21'    { return 'lang.java' }
        default          { return $Cap }
    }
}

# -- Version pins ------------------------------------------------------------
function Get-Extra {
    param($Cap)
    if ($Script:Extras.ContainsKey($Cap)) { return $Script:Extras[$Cap] }
    $key = "EXTRA_$Cap"
    if ($Script:State.ContainsKey($key)) { return $Script:State[$key] }
    return ''
}

function Set-Extra {
    param($Cap, $List)
    $out = @()
    foreach ($v in ($List -split '[,\s]+' | Where-Object { $_ })) {
        if ($out -notcontains $v) { $out += $v }
    }
    $value = ($out -join ',')
    $Script:Extras[$Cap] = $value
    if (-not $Script:DryRun -and -not $Script:ReadOnly -and -not $Script:NoWrite) {
        $Script:State["EXTRA_$Cap"] = $value
        Save-State
    }
}

function Set-ExtraCli {
    param($Cap, $Ver)
    $cur = Get-Extra $Cap
    Set-Extra $Cap (($cur, $Ver) -join ',')
    $Script:ExtraCli[$Cap] = $true
}

function Test-ExtraFromCli {
    param($Cap)
    return $Script:ExtraCli.ContainsKey($Cap)
}

function Load-Extras {
    $Script:Extras = @{}
    foreach ($k in $Script:State.Keys) {
        if ($k -like 'EXTRA_*') { $Script:Extras[$k.Substring(6)] = $Script:State[$k] }
    }
}

function Get-ExtraList {
    param($Cap)
    $v = Get-Extra $Cap
    return @($v -split '[,\s]+' | Where-Object { $_ })
}

function Test-RuntimeExtras {
    param($Cap)
    foreach ($v in (Get-ExtraList $Cap)) {
        switch ($Cap) {
            'lang.python' {
                if (-not (Test-UvPythonInstalled $v)) { return $false }
            }
            'lang.node' {
                if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { return $false }
                if (-not ((& fnm list 2>$null) | Select-String -Pattern "v$([regex]::Escape($v))([.][0-9]|\s|$)" -Quiet)) { return $false }
            }
            'lang.java' {
                if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { return $false }
                & winget list --id "EclipseAdoptium.Temurin.$v.JDK" --exact 2>$null | Out-Null
                if ($LASTEXITCODE -ne 0) { return $false }
            }
        }
    }
    return $true
}

function Get-RuntimeVersions {
    param($Cap)
    switch ($Cap) {
        'lang.python' {
            if (Get-Command uv -ErrorAction SilentlyContinue) {
                return ((& uv python list --only-installed --managed-python 2>$null |
                    Select-String 'cpython-([0-9]+\.[0-9]+\.[0-9]+)-' |
                    ForEach-Object { $_.Matches[0].Groups[1].Value } |
                    Sort-Object { [version]$_ } | Select-Object -Unique) -join ', ')
            }
        }
        'lang.node' {
            if (Get-Command fnm -ErrorAction SilentlyContinue) {
                return ((& fnm list 2>$null |
                    Select-String 'v([0-9]+\.[0-9]+\.[0-9]+)' |
                    ForEach-Object { $_.Matches[0].Groups[1].Value } |
                    Sort-Object { [version]$_ } | Select-Object -Unique) -join ', ')
            }
        }
        'lang.java' {
            $v = Get-JavaMajor
            $x = Get-ExtraList $Cap
            return ((@($v) + $x | Where-Object { $_ }) -join ', ')
        }
    }
    return ''
}

function Get-RuntimeVersionInfo {
    param($Cap)
    $base = switch ($Cap) {
        'lang.python' { "latest $(Get-CatalogVersion 'lang.python' 'latest')" }
        'lang.node'   { "lts $(Get-CatalogVersion 'lang.node' 'lts'), latest $(Get-CatalogVersion 'lang.node' 'latest')" }
        'lang.java'   { "lts $(Get-CatalogVersion 'lang.java' 'stable'), latest $(Get-CatalogVersion 'lang.java' 'latest')" }
    }
    $x = (Get-ExtraList $Cap) -join ', '
    if ($x) { $base = "$base, extras $x" }
    return $base
}

function Install-Extras {
    param($Cap)
    $item = $Script:CatalogIndex[$Cap]
    if (-not $item) { return $true }
    $extras = @()
    if ($item.install.windows.extras) { $extras += @($item.install.windows.extras) }
    if ($Cap -in @('lang.python', 'lang.node', 'lang.java')) { $extras += @(Get-ExtraList $Cap) }
    if ($extras.Count -eq 0) { return $true }
    foreach ($e in $extras) {
        if ($Script:DryRun) {
            switch ($Cap) {
                'lang.python' { Info "[dry-run] uv python install $e" }
                'lang.node'   { Info "[dry-run] fnm install $e" }
                'lang.java'   { Info "[dry-run] winget install --id EclipseAdoptium.Temurin.$e.JDK --exact" }
                default       { Info "[dry-run] winget install --id $e --exact" }
            }
            continue
        }
        switch ($Cap) {
            'lang.python' {
                & uv python install $e | Out-Null
                if ($LASTEXITCODE -ne 0) { Fail "could not install Python $e"; return $false }
            }
            'lang.node' {
                & fnm install $e | Out-Null
                if ($LASTEXITCODE -ne 0) { Fail "could not install Node.js $e"; return $false }
            }
            'lang.java' {
                & winget install --id "EclipseAdoptium.Temurin.$e.JDK" --exact --silent `
                    --accept-package-agreements --accept-source-agreements | Out-Null
                if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189 -and $LASTEXITCODE -ne -1978335135) {
                    Fail "could not install Java $e"; return $false
                }
            }
            default {
                if ($item.install.windows.type -eq 'winget') {
                    & winget install --id $e --exact --silent `
                        --accept-package-agreements --accept-source-agreements | Out-Null
                    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189 -and $LASTEXITCODE -ne -1978335135) {
                        Fail "could not install extra package $e"; return $false
                    }
                }
                else {
                    Warn "no extra-version installer for Windows type '$($item.install.windows.type)'"
                    return $false
                }
            }
        }
    }
    return $true
}

function Test-VersionedCapability {
    param($Cap)
    return ($Cap -in @('lang.python', 'lang.node', 'lang.java'))
}

function Get-PinDefault {
    param($Cap)
    switch ($Cap) {
        'lang.python' { return 'latest' }
        'lang.node'   { return 'lts' }
        'lang.java'   { return 'lts' }
        default       { return '' }
    }
}

function Get-Pin {
    param($Cap)
    if ($Script:Pins.ContainsKey($Cap)) { return $Script:Pins[$Cap] }
    $key = "PIN_$Cap"
    if ($Script:State.ContainsKey($key)) { return $Script:State[$key] }
    return ''
}

function Set-Pin {
    param($Cap, $Ver)
    $Script:Pins[$Cap] = $Ver
    if (-not $Script:DryRun -and -not $Script:ReadOnly -and -not $Script:NoWrite) {
        $Script:State["PIN_$Cap"] = $Ver
        Save-State
    }
}

function Set-CliPin {
    param($Cap, $Ver)
    $Script:PinCli[$Cap] = $Ver
    Set-Pin $Cap $Ver
}

function Test-PinFromCli {
    param($Cap)
    return $Script:PinCli.ContainsKey($Cap)
}

function Load-Pins {
    $Script:Pins = @{}
    foreach ($k in $Script:State.Keys) {
        if ($k -like 'PIN_*') { $Script:Pins[$k.Substring(4)] = $Script:State[$k] }
    }
}

function Test-PinValue {
    param($Cap, $Ver)
    if (-not (Test-VersionedCapability $Cap)) {
        Fail "$Cap does not accept a version pin (only lang.python, lang.node, lang.java)"
        return $false
    }
    if (-not $Ver) { Fail "Version pin for $Cap is empty"; return $false }
    if ($Ver -notmatch '^[A-Za-z0-9._/@:+-]+$') { Fail "Invalid version '$Ver' for $Cap"; return $false }
    if ($Cap -eq 'lang.java' -and $Ver -ne 'lts' -and $Ver -notmatch '^\d+$') {
        Fail "Java pin must be an LTS/GA major such as 21, 25 or 27 (or 'lts')"
        return $false
    }
    return $true
}

function Test-Check {
    param($Check, $Type, $Pkg, $Cap = '')
    $kind = $Check
    $arg = ''
    if ($Check -like '*:*') {
        $kind = $Check.Substring(0, $Check.IndexOf(':'))
        $arg = $Check.Substring($Check.IndexOf(':') + 1)
    }
    switch ($kind) {
        'na'     { return $false }
        'never'  { return $false }
        'any'    {
            # any:cmd:foo|app:C:\... lets a check accept either a PATH command
            # or a GUI application that installs no command at all.
            foreach ($part in ($arg -split '\|')) {
                if (Test-Check $part.Trim() $Type $Pkg $Cap) { return $true }
            }
            return $false
        }
        'cmd'    { return (Test-AnyCommand $arg) }
        'app'    { return (Test-AnyPath $arg) }
        'file'   { return (Test-AnyPath $arg) }
        'marker' {
            foreach ($p in ($arg -split '\|')) {
                $f = Expand-Path $p.Trim()
                if (-not (Test-Path $f)) { continue }
                if (Select-String -Path $f -Pattern '>>> devsetup >>>' -Quiet -ErrorAction SilentlyContinue) { return $true }
            }
            return $false
        }
        'node'   {
            if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { return $false }
            $want = $arg
            if ($want -eq 'lts') {
                $want = Get-Pin $Cap
                if (-not $want) {
                    # No pin: accept the release fnm installed with --lts.
                    $list = & fnm list 2>$null
                    return ([bool]($list | Select-String -Pattern 'lts-latest' -Quiet)) -and (Test-RuntimeExtras $Cap)
                }
            }
            if (-not $want) { return $false }
            $list = & fnm list 2>$null
            $pat = [regex]::Escape($want)
            return ([bool]($list | Select-String -Pattern "v$pat([.][0-9]|\s|$)" -Quiet)) -and (Test-RuntimeExtras $Cap)
        }
        'py'     {
            if (-not (Get-Command uv -ErrorAction SilentlyContinue)) { return $false }
            $want = $arg
            if ($want -eq 'latest') {
                $pin = Get-Pin $Cap
                if ($pin) { $want = $pin } else { $want = Get-LatestPythonVersion }
            }
            if (-not $want) { return $false }
            return ((Test-UvPythonDefault $want) -and (Test-RuntimeExtras $Cap))
        }
        'model'  {
            if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) { return $false }
            $list = & ollama list 2>$null
            return [bool]($list | Select-String -Pattern ([regex]::Escape($arg)) -Quiet)
        }
        'gitcfg' {
            if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $false }
            $v = & git config --global $arg 2>$null
            if (-not $v) { return $false }
            if ($arg -eq 'user.email') {
                $n = & git config --global user.name 2>$null
                if (-not $n) { return $false }
            }
            return $true
        }
        'java'   {
            $want = $arg
            if ($want -eq 'lts') {
                $want = Get-Pin $Cap
                if (-not $want -or $want -eq 'lts') { $want = Get-CatalogVersion 'lang.java' 'stable' }
            }
            return (((Get-JavaMajor) -eq $want) -and (Test-RuntimeExtras $Cap))
        }
        default  { return $false }
    }
}

function Test-TierIncluded {
    param($tier)
    if ($tier -eq 'req') { return $true }
    return ([int]$Script:PresetLevel -ge [int]$tier)
}

# Validate -Items before any phase runs, so a typo fails fast instead of
# quietly selecting nothing.
function Test-ItemFilter {
    param($List)
    $known = @{}
    for ($p = 1; $p -le 11; $p++) {
        Get-Catalog $p | Out-Null
        foreach ($it in $Script:Cat) { $known[$it.Capability] = $true }
    }
    foreach ($tok in ($List -split '[,\s]+' | Where-Object { $_ })) {
        $tok = ConvertTo-CanonicalCapability $tok
        if (-not $known.ContainsKey($tok)) {
            Fail "Unknown capability in -Items: $tok"
            Step 'Run devsetup.ps1 -Audit to see the capability names.'
            return $false
        }
    }
    return $true
}

function Get-HumanMB {
    param($mb)
    if ($mb -ge 1000) {
        return ('{0}.{1} GB' -f [int]($mb / 1000), [int](($mb % 1000) / 100))
    }
    return "$mb MB"
}

# -- Installers --------------------------------------------------------------
function Install-Winget {
    param($Pkg, $Name)
    if ($Script:DryRun) { Info "[dry-run] winget install --id $Pkg --exact"; return $true }
    Info "Installing $Name..."
    & winget install --id $Pkg --exact --source winget --silent `
        --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Null
    $code = $LASTEXITCODE
    # -1978335189 means "already installed", which is a success for us.
    if ($code -eq 0 -or $code -eq -1978335189) {
        Update-SessionPath
        Success "$Name installed"
        return $true
    }
    Fail "winget could not install $Name (exit $code)"
    return $false
}

# jq is the first runtime dependency on every OS. PowerShell can read the
# catalog natively, but install jq at startup anyway so the same machine is
# ready for the Bash entrypoints and for scripts that expect jq.
function Ensure-Jq {
    if (Get-Command jq -ErrorAction SilentlyContinue) { return $true }
    if ($env:DEVSETUP_NO_JQ -eq '1' -or $env:DEVSETUP_SKIP_JQ_INSTALL -eq '1') { return $false }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Warn 'jq is missing and winget was not found.'
        Step 'Install App Installer from the Microsoft Store, then run devsetup again.'
        return $false
    }
    Info 'jq is required to read catalog.json. Installing it first...'
    & winget install --id 'jqlang.jq' --exact --source winget --silent `
        --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Null
    $code = $LASTEXITCODE
    if ($code -eq 0 -or $code -eq -1978335189) {
        Update-SessionPath
        if (Get-Command jq -ErrorAction SilentlyContinue) {
            Success 'jq installed.'
            return $true
        }
    }
    Warn "Could not install jq automatically (winget exit $code)."
    Step 'Install it with: winget install --id jqlang.jq --exact'
    return $false
}

function Install-NpmGlobal {
    param($Pkg, $Name)
    if ($Script:DryRun) { Info "[dry-run] npm install -g $Pkg"; return $true }
    Update-SessionPath
    Enable-NodeEnv
    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
        Warn 'npm is not on PATH, install Node.js first (Phase 3)'
        return $false
    }
    Info "Installing $Name..."
    & npm install -g $Pkg | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Update-SessionPath
        Success "$Name installed"
        return $true
    }
    Fail "npm could not install $Name"
    return $false
}

function Install-UvTool {
    param($Pkg, $Name)
    if ($Script:DryRun) { Info "[dry-run] uv tool install $Pkg"; return $true }
    Update-SessionPath
    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
        Warn 'uv is not on PATH, install uv first (Phase 3)'
        return $false
    }
    Info "Installing $Name..."
    & uv tool install $Pkg | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Update-SessionPath
        Success "$Name installed"
        return $true
    }
    Fail "uv could not install $Name"
    return $false
}

function Install-UvPython {
    param($Ver, $Cap)
    if ($Ver -eq 'latest') { $Ver = Get-LatestPythonVersion }
    if (-not $Ver) {
        if ($Script:DryRun) {
            Info '[dry-run] uv python install --default (latest stable; resolved after uv is installed)'
            return $true
        }
        Fail 'could not resolve the latest Python version; install uv first (lang.uv)'
        return $false
    }
    if ($Script:DryRun) { Info "[dry-run] uv python install --default $Ver"; return $true }
    Update-SessionPath
    if (Test-UvPythonDefault $Ver) {
        Info "Python $Ver already installed and on PATH"
        if ($Cap) { $Script:State["TAG_$Cap"] = $Ver; Save-State }
        return $true
    }
    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) { Warn 'uv missing'; return $false }
    Info "Installing Python $Ver via uv (no compiling)..."
    & uv python install --default $Ver | Out-Null
    if ($LASTEXITCODE -eq 0) {
        if ($Cap) { $Script:State["TAG_$Cap"] = $Ver; Save-State }
        Success "Python $Ver installed (python3 and python point to it)"
        return $true
    }
    Fail "uv could not install Python $Ver"
    return $false
}

function Install-FnmNode {
    param($Ver, $Cap)
    if ($Ver -eq 'lts') {
        if ($Script:DryRun) { Info '[dry-run] fnm install --lts && fnm default lts-latest'; return $true }
        Update-SessionPath
        if ((Get-Command fnm -ErrorAction SilentlyContinue) -and ((& fnm list 2>$null) | Select-String -Pattern 'lts-latest' -Quiet)) {
            Info 'Node.js latest LTS already installed'
            return $true
        }
        if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { Warn 'fnm missing'; return $false }
        Info 'Installing Node.js latest LTS...'
        & fnm install --lts | Out-Null
        if ($LASTEXITCODE -eq 0) {
            & fnm default lts-latest | Out-Null
            Enable-NodeEnv
            if ($Cap) { $Script:State["TAG_$Cap"] = 'lts'; Save-State }
            Success 'Node.js latest LTS installed'
            return $true
        }
        Fail 'fnm could not install Node.js latest LTS'
        return $false
    }
    if ($Script:DryRun) { Info "[dry-run] fnm install $Ver"; return $true }
    Update-SessionPath
    if ((Get-Command fnm -ErrorAction SilentlyContinue) -and ((& fnm list 2>$null) | Select-String -Pattern "v$Ver" -Quiet)) {
        Info "Node.js $Ver already installed"
        return $true
    }
    if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { Warn 'fnm missing'; return $false }
    Info "Installing Node.js $Ver..."
    & fnm install $Ver | Out-Null
    if ($LASTEXITCODE -eq 0) {
        & fnm default $Ver | Out-Null
        Enable-NodeEnv
        Success "Node.js $Ver installed"
        return $true
    }
    Fail "fnm could not install Node.js $Ver"
    return $false
}

function Install-OllamaModel {
    param($Model)
    if ($Script:DryRun) { Info "[dry-run] ollama pull $Model"; return $true }
    Update-SessionPath
    if ((Get-Command ollama -ErrorAction SilentlyContinue) -and ((& ollama list 2>$null) | Select-String -Pattern $Model -Quiet)) {
        Info "$Model already pulled"
        return $true
    }
    if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) { Warn 'ollama missing'; return $false }
    Info "Pulling $Model (this is the slow one)..."
    & ollama pull $Model
    if ($LASTEXITCODE -eq 0) { Success "$Model pulled"; return $true }
    Fail "could not pull $Model"
    return $false
}

# -- Actions -----------------------------------------------------------------
function Invoke-GitIdentity {
    $name = $null
    $email = $null
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $name = & git config --global user.name 2>$null
        $email = & git config --global user.email 2>$null
    }
    if ($name -and $email) { Info "Git identity already set ($name <$email>)"; return $true }
    if ($Script:DryRun) { Info '[dry-run] git config --global user.name / user.email'; return $true }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Warn 'Git is not on PATH; install it first (Phase 2).'
        return $false
    }
    Info 'Git needs a name and email on every commit.'
    $n = $env:DEVSETUP_GIT_NAME
    $e = $env:DEVSETUP_GIT_EMAIL
    if (-not $Script:AssumeYes) {
        $answer = Read-Host '    Your name'
        if ($answer) { $n = $answer }
        $answer = Read-Host '    Your email'
        if ($answer) { $e = $answer }
    }
    if ($n) { & git config --global user.name $n }
    if ($e) { & git config --global user.email $e }
    if (-not $n -or -not $e) {
        Warn 'Git identity is incomplete; set DEVSETUP_GIT_NAME and DEVSETUP_GIT_EMAIL, or re-run without -Yes.'
        $Script:NeedsInput += 'Git identity'
        return $true
    }
    Success 'Git identity configured'
    return $true
}

function Invoke-SshKey {
    $key = Join-Path $env:USERPROFILE '.ssh\id_ed25519'
    if (Test-Path $key) { Info 'SSH key already exists'; return $true }
    if ($Script:DryRun) { Info '[dry-run] ssh-keygen -t ed25519'; return $true }
    if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        Warn 'ssh-keygen is not available; install Git for Windows or OpenSSH.'
        return $false
    }
    $email = & git config --global user.email 2>$null
    if (-not $email) { $email = 'user@localhost' }
    $dir = Join-Path $env:USERPROFILE '.ssh'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Info 'Creating an Ed25519 SSH key...'
    & ssh-keygen -t ed25519 -C $email -f $key -N '' | Out-Null
    if (Test-Path $key) {
        Success 'Key created.'
        Step 'Public key (paste into GitHub, Settings, SSH keys):'
        Write-Host ''
        Get-Content "$key.pub" | Write-Host
        Write-Host ''
        return $true
    }
    Fail 'ssh-keygen failed'
    return $false
}

function Invoke-Workspace {
    $base = Join-Path $env:USERPROFILE 'dev'
    if ($Script:DryRun) { Info "[dry-run] create $base\..."; return $true }
    foreach ($d in @('personal','work','open-source','data-stack','ai-experiments','automation','playground')) {
        $p = Join-Path $base $d
        if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
    }
    Success "Workspace folders ready at $base"
    return $true
}

function Invoke-DataStack {
    $base = Join-Path (Join-Path $env:USERPROFILE 'dev') 'data-stack'
    $file = Join-Path $base 'docker-compose.yml'
    if (Test-Path $file) { Info 'Data stack file already exists'; return $true }
    if ($Script:DryRun) { Info "[dry-run] write $file"; return $true }
    if (-not (Test-Path $base)) { New-Item -ItemType Directory -Path $base -Force | Out-Null }
    $compose = @'
# Local dev data stack. Start:  docker compose up -d
services:
  postgres:
    image: postgres:16.10-alpine
    container_name: dev_postgres
    restart: unless-stopped
    ports: ["127.0.0.1:5432:5432"]
    environment:
      POSTGRES_USER: dev_user
      POSTGRES_PASSWORD: dev_password
      POSTGRES_DB: dev_database
    volumes: [postgres_data:/var/lib/postgresql/data]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U dev_user"]
      interval: 5s
      timeout: 5s
      retries: 5
  mysql:
    image: mysql:8.4.6
    container_name: dev_mysql
    restart: unless-stopped
    ports: ["127.0.0.1:3306:3306"]
    environment:
      MYSQL_ROOT_PASSWORD: root_password
      MYSQL_DATABASE: dev_db
    volumes: [mysql_data:/var/lib/mysql]
  mariadb:
    image: mariadb:11.4.14
    container_name: dev_mariadb
    restart: unless-stopped
    ports: ["127.0.0.1:3307:3306"]
    environment:
      MARIADB_ROOT_PASSWORD: root_password
      MARIADB_DATABASE: maria_db
    volumes: [mariadb_data:/var/lib/mysql]
  redis:
    image: redis:7.4.2-alpine
    container_name: dev_redis
    restart: unless-stopped
    ports: ["127.0.0.1:6379:6379"]
    volumes: [redis_data:/data]
  chroma:
    image: chromadb/chroma:1.0.20
    container_name: dev_chroma
    restart: unless-stopped
    ports: ["127.0.0.1:8000:8000"]
    environment:
      IS_PERSISTENT: "TRUE"
      PERSIST_DIRECTORY: /chroma/chroma
    volumes: [chroma_data:/chroma/chroma]
volumes:
  postgres_data:
  mysql_data:
  mariadb_data:
  redis_data:
  chroma_data:
'@
    Write-TextFile $file @($compose)
    Success "Data stack written to $file"
    Step 'Start it with: cd ~/dev/data-stack; docker compose up -d'
    return $true
}

function Set-ManagedBlock {
    param($File, $Body)
    if ($Script:DryRun) { Info "[dry-run] update managed block in $File"; return $true }
    $lines = @()
    $inside = $false
    $balanced = $true
    if (Test-Path $File) {
        Copy-Item $File "$File.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
        foreach ($l in (Get-Content $File)) {
            if ($l -match '^# >>> devsetup >>>') {
                if ($inside) { $balanced = $false }
                $inside = $true
                continue
            }
            if ($l -match '^# <<< devsetup <<<') {
                if (-not $inside) { $balanced = $false }
                $inside = $false
                continue
            }
            if (-not $inside) { $lines += $l }
        }
        if ($inside) { $balanced = $false }
        if (-not $balanced) {
            Warn "Unbalanced devsetup markers in $File; leaving it untouched."
            return $false
        }
    }
    $lines += ''
    $lines += '# >>> devsetup >>> managed by devsetup.ps1, edits below are overwritten'
    $lines += $Body
    $lines += '# <<< devsetup <<<'
    Write-TextFile -Path $File -Lines $lines -Bom
    return $true
}

function Invoke-ShellProfile {
    if ($Script:DryRun) { Info '[dry-run] update the PowerShell profile'; return $true }
    $body = @'
# Node versions
if (Get-Command fnm -ErrorAction SilentlyContinue) {
    fnm env --use-on-cd | Out-String | Invoke-Expression
}
# Prompt
if (Get-Command starship -ErrorAction SilentlyContinue) {
    Invoke-Expression (&starship init powershell)
}
# zoxide
if (Get-Command zoxide -ErrorAction SilentlyContinue) {
    Invoke-Expression (& { (zoxide init powershell | Out-String) })
}
# direnv
if (Get-Command direnv -ErrorAction SilentlyContinue) {
    Invoke-Expression (& { (direnv hook powershell | Out-String) })
}
# Aliases
Set-Alias -Name ll -Value ls -Force -ErrorAction SilentlyContinue
function gs { git status -sb }
function gd { git diff }
function gl { git log --oneline --graph --decorate -20 }
function dps { docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" }
function c { param($n) if ($n) { Set-Location (Join-Path $env:USERPROFILE "dev\$n") } else { Get-ChildItem (Join-Path $env:USERPROFILE 'dev') } }
function datastack { Push-Location (Join-Path $env:USERPROFILE 'dev\data-stack'); docker compose @args; Pop-Location }
'@
    $profilePath = $PROFILE.CurrentUserAllHosts
    if (-not $profilePath) {
        $profilePath = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\profile.ps1'
    }
    if (-not (Test-Path $profilePath)) {
        $dir = Split-Path $profilePath -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        New-Item -ItemType File -Path $profilePath -Force | Out-Null
    }
    if (-not (Set-ManagedBlock -File $profilePath -Body $body)) {
        Warn 'PowerShell profile was not changed because its devsetup markers are unbalanced.'
        return $false
    }
    if ($Script:DryRun) { return $true }
    $mark = Join-Path $env:USERPROFILE '.devsetup\profile-applied'
    New-Item -ItemType Directory -Path (Split-Path $mark) -Force | Out-Null
    Write-TextFile $mark @((Get-Date -Format o))
    Success "PowerShell profile updated at $profilePath (backup kept alongside the original)"
    Step "Reload with: . `$PROFILE"
    return $true
}

function Invoke-Snapshot {
    $out = Join-Path (Join-Path $env:USERPROFILE 'dev') 'winget-apps.json'
    if ($Script:DryRun) { Info "[dry-run] winget export $out"; return $true }
    $dev = Join-Path $env:USERPROFILE 'dev'
    if (-not (Test-Path $dev)) { New-Item -ItemType Directory -Path $dev -Force | Out-Null }
    & winget export -o $out --accept-source-agreements | Out-Null
    if (Test-Path $out) {
        Success "Snapshot written to $out"
        Step "On a new machine: winget import -i $out"
        return $true
    }
    Warn 'Could not write the winget snapshot'
    return $false
}

function Invoke-MkcertCA {
    if ($Script:DryRun) { Info '[dry-run] mkcert -install'; return $true }
    if (-not (Get-Command mkcert -ErrorAction SilentlyContinue)) { Warn 'mkcert not installed'; return $false }
    & mkcert -install
    if ($LASTEXITCODE -eq 0) { Success 'Local CA trusted'; return $true }
    Warn 'Could not trust the local CA'
    return $false
}

function Invoke-Cleanup {
    if ($Script:DryRun) { Info '[dry-run] clear temp files'; return $true }
    Info 'Cleaning up...'
    try {
        Get-ChildItem $env:TEMP -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like 'devsetup-*' -and $_.LastWriteTime -lt (Get-Date).AddDays(-7) } |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    } catch { }
    Success 'Cleanup done'
    return $true
}

function Invoke-Action {
    param($cap)
    switch ($cap) {
        'git.identity'    { return Invoke-GitIdentity }
        'git.sshkey'      { return Invoke-SshKey }
        'ws.dirs'         { return Invoke-Workspace }
        'ws.datastack'    { return Invoke-DataStack }
        'ws.shellprofile' { return Invoke-ShellProfile }
        'ws.brewfile'     { return Invoke-Snapshot }
        'fin.mkcertca'    { return Invoke-MkcertCA }
        'fin.cleanup'     { return Invoke-Cleanup }
        default           { Warn "unknown action $cap"; return $false }
    }
}

function Install-Manual {
    param($Name, $Instruction)
    if ($Script:DryRun) {
        Info "[dry-run] $Name would be left for you to install manually"
        Step $Instruction
        return $true
    }
    Warn "$Name has no unattended installer on Windows."
    Step $Instruction
    if ($Script:AssumeYes) {
        Warn "$Name skipped: install it manually, then re-run."
        $Script:NeedsInput += $Name
        return $true
    }
    $a = Read-Host '    Press Enter once installed, or type skip'
    if ($a -eq 'skip') { Info "$Name skipped by you"; return $true }
    Success "$Name marked as installed by you"
    return $true
}

# -- Post-install wiring -----------------------------------------------------
# Some tools need one command after the installer before they are usable.
# This mirrors platform_post_install in lib/platform-linux.sh and
# lib/platform-macos.sh. It runs only after a successful install, never in a
# dry run, and is safe to repeat: an existing delta pager is left alone.
function Invoke-PostInstall {
    param($Action, $Name)
    if (-not $Action -or $Script:DryRun) { return }
    switch ($Action) {
        'git.delta' {
            if (-not (Get-Command delta -ErrorAction SilentlyContinue)) { return }
            if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return }
            $configured = $false
            try {
                $pager = (& git config --global core.pager 2>$null | Out-String).Trim()
                $configured = ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($pager))
            }
            catch { $configured = $false }
            if (-not $configured) {
                & git config --global core.pager delta 2>$null
                & git config --global interactive.diffFilter 'delta --color-only' 2>$null
                & git config --global delta.navigate true 2>$null
                & git config --global merge.conflictStyle zdiff3 2>$null
                Success 'Git configured to use delta'
            }
        }
        'git.lfs' {
            if (-not (Get-Command git-lfs -ErrorAction SilentlyContinue)) { return }
            if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return }
            & git lfs install --skip-repo 2>$null | Out-Null
            Success 'Git LFS filters installed'
        }
        'ollama' {
            if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) { return }
            & ollama list 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) {
                # Windows installs Ollama as a service or a login app; start
                # whichever exists, then wait for the API like the Bash side.
                if (Get-Service ollama -ErrorAction SilentlyContinue) {
                    try { Start-Service ollama -ErrorAction Stop } catch { }
                }
                else {
                    $app = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama app.exe'
                    if (Test-Path $app) {
                        try { Start-Process -FilePath $app -ErrorAction Stop | Out-Null } catch { }
                    }
                }
            }
            $waited = 0
            while ($true) {
                & ollama list 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) { break }
                Start-Sleep -Seconds 2
                $waited += 2
                if ($waited -ge 30) {
                    Warn "$Name is installed but not answering yet; model pulls may fail."
                    break
                }
            }
        }
    }
}

function Install-Capability {
    param($cap, $name)
    $r = Resolve-Capability $cap
    $type = $r[0]
    $pkg = $r[1]
    switch ($type) {
        'na'            { Info "$name is not available on Windows, skipped"; return $true }
        'builtin'       { Info "$name ships with Windows ($pkg), nothing to install"; return $true }
        'winget'        { return (Install-Winget $pkg $name) }
        'npm-g'         { return (Install-NpmGlobal $pkg $name) }
        'uv-tool'       { return (Install-UvTool $pkg $name) }
        'uv-py'         { return (Install-UvPython $pkg $cap) }
        'fnm-node'      { return (Install-FnmNode $pkg $cap) }
        'ollama-model'  { return (Install-OllamaModel $pkg) }
        'manual'        { return (Install-Manual $name $pkg) }
        'action'        { return (Invoke-Action $pkg) }
        default         { Warn "no installer for type '$type'"; return $false }
    }
}

# -- Revert plan -------------------------------------------------------------
# Read-only twin of cmd_revert_plan in lib/common.sh: prints the commands that
# would remove what devsetup installed, and never runs them. A winget package
# that merely exists (installed by hand or by another tool) is left out.
$Script:WingetList = $null

function Get-WingetListOutput {
    # One `winget list` call for the whole plan: a per-package --id query would
    # take a minute on a full machine.
    if ($null -ne $Script:WingetList) { return $Script:WingetList }
    $Script:WingetList = ''
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { return $Script:WingetList }
    try {
        $Script:WingetList = (& winget list --accept-source-agreements 2>$null | Out-String)
    }
    catch { $Script:WingetList = '' }
    return $Script:WingetList
}

function Test-WingetInstalled {
    param($Pkg)
    if (-not $Pkg) { return $false }
    $text = Get-WingetListOutput
    if (-not $text) { return $false }
    return [bool]($text -match "(?m)(^|\s)$([regex]::Escape($Pkg))(\s|$)")
}

function Test-RevertInstalled {
    param($Type, $Pkg)
    switch ($Type) {
        'winget' { return (Test-WingetInstalled $Pkg) }
        'npm-g' {
            if (-not $Pkg -or -not (Get-Command npm -ErrorAction SilentlyContinue)) { return $false }
            $out = & npm ls -g --depth=0 $Pkg 2>$null | Out-String
            return ($LASTEXITCODE -eq 0 -and [bool]($out -match [regex]::Escape($Pkg)))
        }
        'uv-tool' {
            if (-not $Pkg -or -not (Get-Command uv -ErrorAction SilentlyContinue)) { return $false }
            $out = & uv tool list 2>$null | Out-String
            return [bool]($out -match "(?m)^\s*$([regex]::Escape($Pkg))\s")
        }
        'uv-py' { return (Test-UvPythonInstalled $Pkg) }
        'fnm-node' {
            if (-not $Pkg -or -not (Get-Command fnm -ErrorAction SilentlyContinue)) { return $false }
            $out = & fnm list 2>$null | Out-String
            if ($Pkg -eq 'lts') { return [bool]($out -match 'lts-latest') }
            return [bool]($out -match "v$([regex]::Escape($Pkg))([.][0-9]|\s|$)")
        }
        'ollama-model' {
            if (-not $Pkg -or -not (Get-Command ollama -ErrorAction SilentlyContinue)) { return $false }
            $out = & ollama list 2>$null | Out-String
            return [bool]($out -match [regex]::Escape($Pkg))
        }
        default { return $false }
    }
}

function Get-RevertCommand {
    param($Cap, $Type, $Pkg)
    $lines = @()
    switch ($Type) {
        'winget'       { $lines += "winget uninstall --id $Pkg --exact --accept-source-agreements" }
        'npm-g'        { $lines += "npm uninstall -g $Pkg" }
        'uv-tool'      { $lines += "uv tool uninstall $Pkg" }
        'uv-py'        {
            if ($Pkg -eq 'latest') {
                $ver = $Script:State["TAG_$($Cap)"]
                if ($ver) { $lines += "uv python uninstall $ver" }
                else { $lines += '# Python was installed by uv; run: uv python uninstall <version>' }
            }
            else { $lines += "uv python uninstall $Pkg" }
        }
        'fnm-node'     {
            if ($Pkg -eq 'lts') { $lines += 'fnm uninstall lts-latest' }
            else { $lines += "fnm uninstall $Pkg" }
        }
        'ollama-model' { $lines += "ollama rm $Pkg" }
    }
    if ($Cap -in @('lang.python', 'lang.node', 'lang.java')) {
        foreach ($e in (Get-ExtraList $Cap)) {
            switch ($Cap) {
                'lang.python' { $lines += "uv python uninstall $e" }
                'lang.node'   { $lines += "fnm uninstall $e" }
                'lang.java'   { $lines += "winget uninstall --id EclipseAdoptium.Temurin.$e.JDK --exact --accept-source-agreements" }
            }
        }
    }
    return $lines
}

function Write-RevertEntry {
    param($Name, $Commands)
    # Name on a comment line, then one command per line, so the output can be
    # copied into a shell directly.
    Write-Host "    # $Name"
    foreach ($cmd in $Commands) { Write-Host "    $cmd" }
}

function Invoke-RevertPlan {
    $attributed = $false
    foreach ($k in $Script:State.Keys) {
        if ($k -like 'INSTALLED_*') { $attributed = $true; break }
    }

    Header 'Revert plan'
    Write-Host '  Commands are printed only. Nothing is removed.' -ForegroundColor DarkGray
    if (-not $attributed) {
        Warn 'No install history found; this may list tools you installed yourself.'
    }

    $found = 0
    for ($p = 1; $p -le 11; $p++) {
        Get-Catalog $p | Out-Null
        $printedPhase = $false
        foreach ($it in $Script:Cat) {
            $cap = $it.Capability
            $r = Resolve-Capability $cap
            $type = $r[0]
            $pkg = $r[1]
            if ($type -eq 'na' -or $type -eq 'builtin' -or $type -eq 'action') { continue }
            # Once devsetup has recorded installs, trust only that history.
            if ($attributed -and $Script:State["INSTALLED_$($cap)"] -ne '1') { continue }
            if (-not (Test-RevertInstalled $type $pkg)) { continue }
            $cmds = @(Get-RevertCommand $cap $type $pkg)
            if ($cmds.Count -eq 0) { continue }
            if (-not $printedPhase) {
                Write-Host ''
                Write-Host "  $p. $(Get-PhaseTitle $p)" -ForegroundColor White
                $printedPhase = $true
            }
            Write-RevertEntry $it.Name $cmds
            $found++
        }
    }

    Write-Host ''
    if ($found -eq 0) {
        Info 'Nothing installed by devsetup was found.'
    }
    else {
        Info 'Copy the lines you need. Package caches and config are left alone.'
    }
}

# -- Update mode -------------------------------------------------------------
# Separate from the install screen on purpose: this only touches tools that
# are already installed, and nothing here can remove or downgrade anything.
function Test-UpdateCapable {
    param($type)
    switch ($type) {
        'winget'       { return $true }
        'npm-g'        { return $true }
        'uv-tool'      { return $true }
        'uv-py'        { return $true }
        'fnm-node'     { return $true }
        'ollama-model' { return $true }
        default        { return $false }
    }
}

function Get-LatestNodeLts {
    # fnm's remote LTS list is ordered; the last line is the newest LTS.
    if (Get-Command fnm -ErrorAction SilentlyContinue) {
        $v = (& fnm ls-remote --lts 2>$null | Select-Object -Last 1)
        if ($v -and "$v" -match 'v(\d+\.\d+\.\d+)') { return $Matches[1] }
    }
    return (Get-CatalogVersion 'lang.node' 'lts')
}

function Get-FnmDefaultVersion {
    if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { return '' }
    $v = (& fnm default 2>$null | Out-String).Trim()
    $v = ($v -replace '^v', '' -replace '.*->', '').Trim()
    if ($v -notmatch '^\d') {
        $v = (& fnm list 2>$null | Select-String -Pattern '\*\s+v([0-9.]+)' | Select-Object -First 1)
        if ($v -and "$v" -match 'v([0-9.]+)') { $v = $Matches[1] } else { $v = '' }
    }
    return $v
}

function Get-UpdateState {
    param($Type, $Pkg, $Cap = '')
    if ($Cap -in @('lang.python', 'lang.node', 'lang.java') -and -not (Test-RuntimeExtras $Cap)) {
        return 1
    }
    switch ($Type) {
        'uv-py' {
            if (Get-Pin $Cap) { return 2 }
            $want = Get-LatestPythonVersion
            if (-not $want) { return 2 }
            if (Test-UvPythonInstalled $want) { return 0 }
            return 1
        }
        'fnm-node' {
            if (Get-Pin $Cap) { return 2 }
            $want = Get-LatestNodeLts
            $have = Get-FnmDefaultVersion
            if ($want -and $have -and $want -ne $have) { return 1 }
            return 0
        }
        'winget' {
            if (-not $Script:WingetUpgradable) { return 2 }
            if ($Script:WingetUpgradable -match [regex]::Escape($Pkg)) { return 1 }
            return 0
        }
        'npm-g' {
            if (-not $Script:NpmOutdated) { return 2 }
            if ($Script:NpmOutdated -match [regex]::Escape($Pkg)) { return 1 }
            return 0
        }
        default { return 2 }
    }
}

function Build-UpdateList {
    $Script:WingetUpgradable = ''
    $Script:NpmOutdated = ''
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        try { $Script:WingetUpgradable = (& winget upgrade --include-unknown --accept-source-agreements 2>$null | Out-String) } catch { }
    }
    if (Get-Command npm -ErrorAction SilentlyContinue) {
        try { $Script:NpmOutdated = (& npm outdated -g --parseable 2>$null | Out-String) } catch { }
    }
    $list = New-Object System.Collections.ArrayList
    for ($p = 1; $p -le 11; $p++) {
        Get-Catalog $p | Out-Null
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na') { continue }
            if (-not (Test-UpdateCapable $r[0])) { continue }
            if (-not (Test-Check $it.Check $r[0] $r[1] $it.Capability)) { continue }
            $state = Get-UpdateState $r[0] $r[1] $it.Capability
            $info = ''
            if ($it.Capability -in @('lang.python', 'lang.node', 'lang.java')) {
                $info = "installed: $(Get-RuntimeVersions $it.Capability)  |  $(Get-RuntimeVersionInfo $it.Capability)"
            }
            [void]$list.Add([pscustomobject]@{
                Capability = $it.Capability
                Name       = $it.Name
                Type       = $r[0]
                Pkg        = $r[1]
                State      = $state
                Info       = $info
                Selected   = ($state -eq '1')
            })
        }
    }
    return ,$list
}

function Show-UpdateList {
    param($items)
    Write-Host ''
    Rule
    Write-Host '  Update installed tools' -ForegroundColor Cyan
    Rule
    Write-Host '  Only tools already on this machine are listed. Nothing is removed.' -ForegroundColor DarkGray
    Write-Host ''
    for ($i = 0; $i -lt $items.Count; $i++) {
        $box = if ($items[$i].Selected) { '[x] ' } else { '[ ] ' }
        $colour = if ($items[$i].Selected) { 'Cyan' } else { 'DarkGray' }
        $status = switch ("$($items[$i].State)") {
            '1'     { 'update available' }
            '0'     { 'up to date' }
            default { 'installed' }
        }
        Write-Host ('  {0,2} {1} {2,-28} {3}' -f ($i + 1), $box, $items[$i].Name, $status) -ForegroundColor $colour
        if ($items[$i].Info) { Write-Host "       $($items[$i].Info)" -ForegroundColor DarkGray }
    }
    Write-Host ''
    Show-Keys 'update'
    $n = @($items | Where-Object { $_.Selected }).Count
    Write-Host "  $n selected"
    Write-Host ''
}

function Update-Capability {
    param($item)
    if ($Script:DryRun) { Info "[dry-run] update $($item.Pkg) via $($item.Type)"; return $true }
    switch ($item.Type) {
        'winget' {
            & winget upgrade --id $item.Pkg --exact --source winget --silent `
                --accept-package-agreements --accept-source-agreements | Out-Null
            if ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq -1978335189 -or $LASTEXITCODE -eq -1978335135) {
                Success "$($item.Name) updated"
                return $true
            }
            Fail "could not update $($item.Name)"; return $false
        }
        'npm-g' {
            & npm install -g "$($item.Pkg)@latest" | Out-Null
            if ($LASTEXITCODE -eq 0) { Success "$($item.Name) updated"; return $true }
            Fail "could not update $($item.Name)"; return $false
        }
        'uv-tool' {
            & uv tool upgrade $item.Pkg | Out-Null
            if ($LASTEXITCODE -eq 0) { Success "$($item.Name) updated"; return $true }
            Fail "could not update $($item.Name)"; return $false
        }
        'uv-py' {
            $latest = $item.Pkg -eq 'latest'
            $ver = if ($latest) { Get-LatestPythonVersion } else { $item.Pkg }
            if (-not $ver) { Fail 'could not resolve the latest Python version'; return $false }
            if ($latest) { & uv python upgrade $ver 2>$null | Out-Null }
            & uv python install --default $ver | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $Script:State["TAG_$($item.Capability)"] = $ver
                Save-State
                Success "Python $ver updated"
                return $true
            }
            Fail "could not update Python $ver"; return $false
        }
        'fnm-node' {
            if ($item.Pkg -eq 'lts') {
                & fnm install --lts | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    & fnm default lts-latest | Out-Null
                    Success 'Node.js latest LTS updated'
                    return $true
                }
                Fail 'could not update Node.js latest LTS'; return $false
            }
            & fnm install $item.Pkg | Out-Null
            if ($LASTEXITCODE -eq 0) { Success "Node.js $($item.Pkg) updated"; return $true }
            Fail "could not update Node.js $($item.Pkg)"; return $false
        }
        'ollama-model' {
            & ollama pull $item.Pkg | Out-Null
            if ($LASTEXITCODE -eq 0) { Success "$($item.Pkg) refreshed"; return $true }
            Fail "could not refresh $($item.Pkg)"; return $false
        }
        default { Warn "no update path for $($item.Type)"; return $false }
    }
}

function Write-UpdateResult {
    param([int]$Count, [int]$Failed)
    if ($Failed -eq 0) {
        if ($Script:DryRun) {
            Info "Dry run: all $Count selected tool(s) would be updated; nothing was changed."
        }
        else {
            Success "All $Count selected tool(s) updated."
        }
    }
    else { Warn "$Failed of $Count could not be updated." }
}

function Invoke-UpdateMode {
    Info 'Checking what is installed...'
    $items = Build-UpdateList
    if ($items.Count -eq 0) {
        Warn 'Nothing on this machine can be updated by this script yet.'
        return 0
    }

    while ($true) {
        Show-UpdateList $items
        $answer = Read-Host '  >'
        $a = "$answer".Trim().ToLower()
        if ($a -eq '') { break }
        elseif ($a -eq 'all' -or $a -eq 'a') { foreach ($it in $items) { $it.Selected = $true } }
        elseif ($a -eq 'none' -or $a -eq 'n') { foreach ($it in $items) { $it.Selected = $false } }
        elseif ($a -eq '?') { Write-Host '  Type numbers to select, -3 to remove, all, none, enter to continue.' }
        elseif ($a -eq 'q') { Info 'Nothing was updated.'; return 0 }
        else {
            foreach ($tok in ($answer -split '[,\s]+' | Where-Object { $_ })) {
                $want = $true
                if ($tok.StartsWith('-') -or $tok.StartsWith('!')) { $want = $false; $tok = $tok.Substring(1) }
                if ($tok -notmatch '^\d+$') { Warn "'$tok' is not a number"; continue }
                $n = [int]$tok - 1
                if ($n -lt 0 -or $n -ge $items.Count) { Warn "There is no item $tok"; continue }
                $items[$n].Selected = $want
            }
        }
    }

    $chosen = @($items | Where-Object { $_.Selected })
    if ($chosen.Count -eq 0) { Info 'Nothing selected, so nothing was updated.'; return 0 }

    if (-not $Script:AssumeYes) {
        $go = Read-Host ("  Update {0} tool(s)? [Y/n]" -f $chosen.Count)
        if ($go -and $go -notmatch '^[Yy]') { Info 'Cancelled.'; return 0 }
    }

    $failed = 0
    $i = 0
    foreach ($it in $items) {
        if (-not $it.Selected) { continue }
        $i++
        Write-Host ''
        Write-Host "  ($i/$($chosen.Count)) $($it.Name)" -ForegroundColor White
        if (-not (Update-Capability $it)) { $failed++ }
        elseif (-not (Install-Extras $it.Capability)) { $failed++ }
    }

    Write-Host ''
    Write-UpdateResult -Count $chosen.Count -Failed $failed
    Write-Host ''
    return $failed
}

# -- Catalog self-update -----------------------------------------------------
function Invoke-SelfUpdate {
    Info 'Checking upstream versions...'
    try {
        $python = Invoke-RestMethod 'https://endoflife.date/api/python.json'
        $node = Invoke-RestMethod 'https://endoflife.date/api/nodejs.json'
        $java = Invoke-RestMethod 'https://endoflife.date/api/eclipse-temurin.json'
        $pg = Invoke-RestMethod 'https://endoflife.date/api/postgresql.json'
    }
    catch {
        Fail 'Could not fetch upstream version information.'
        Step 'Check your network and try again; catalog.json was not changed.'
        return $false
    }

    $py = ($python | Where-Object { $_.cycle -like '3.*' } | Select-Object -First 1).latest
    $nodeLatest = $node[0].latest
    $nodeLts = ($node | Where-Object { $_.lts -ne $false } | Sort-Object { [datetime]$_.lts } | Select-Object -Last 1).latest
    $javaLatest = $java[0].cycle
    $javaLts = ($java | Where-Object { $_.lts -eq $true } | Select-Object -First 1).cycle
    $pgLatest = $pg[0].latest
    $pgStable = $pg[0].cycle

    if (-not $py -or -not $nodeLts -or -not $javaLts -or -not $pgLatest) {
        Fail 'Could not read upstream version information.'
        return $false
    }

    Write-Host ''
    Write-Host ('  {0,-24} {1}' -f 'Python latest:', $py)
    Write-Host ('  {0,-24} {1}' -f 'Node latest:', $nodeLatest)
    Write-Host ('  {0,-24} {1}' -f 'Node LTS:', $nodeLts)
    Write-Host ('  {0,-24} {1}' -f 'Java latest:', $javaLatest)
    Write-Host ('  {0,-24} {1}' -f 'Java LTS:', $javaLts)
    Write-Host ('  {0,-24} {1}' -f 'PostgreSQL latest:', $pgLatest)
    Write-Host ('  {0,-24} {1}' -f 'PostgreSQL major:', $pgStable)
    Write-Host ''

    if ($Script:DryRun) {
        Info 'Dry run: catalog.json was not changed.'
        return $true
    }
    if (-not $Script:AssumeYes) {
        $go = Read-Host '  Update catalog.json to these versions? [Y/n]'
        if ($go -and $go -notmatch '^[Yy]') { Info 'Cancelled.'; return $true }
    }

    foreach ($item in $Script:CatalogIndex.Values) {
        if (-not $item.version) { continue }
        switch ($item.version.source) {
            'python' {
                $item.version.latest = $py
                $item.version.stable = $py
            }
            'nodejs' {
                $item.version.latest = $nodeLatest
                $item.version.lts = $nodeLts
                $item.version.stable = $nodeLts
            }
            'eclipse-temurin' {
                $item.version.latest = $javaLatest
                $item.version.lts = $javaLts
                $item.version.stable = $javaLts
            }
            'postgresql' {
                $item.version.latest = $pgLatest
                $item.version.stable = $pgStable
            }
        }
    }

    $json = $Script:Catalog | ConvertTo-Json -Depth 20
    Write-TextFile $Script:CatalogFile (($json -replace "`r", '') -split "`n")
    Success 'catalog.json updated'
    Step 'Commit catalog.json so other machines use the same versions.'
    return $true
}

# -- Add a catalog item -------------------------------------------------------
function Get-AddArea {
    param($Name)
    switch ($Name.ToLower()) {
        { $_ -in @('python','node','go','rust','java','ruby','php','elixir','erlang','kotlin','scala','clojure','haskell','perl','lua','zig','nim') } { return 'lang' }
        { $_ -in @('kubectl','helm','docker','terraform','aws','gcloud','az','k9s','flyctl','lazydocker') } { return 'ops' }
        { $_ -in @('psql','pgcli','redis-cli','mongo','mysql') } { return 'data' }
        { $_ -in @('code','cursor','warp','iterm','postman','dbeaver') } { return 'app' }
        default { return 'tools' }
    }
}

function New-InstallEntry {
    param($Type, $Package, $Extra)
    $h = [ordered]@{ type = $Type }
    if ($Package) { $h.package = $Package }
    if ($Extra) { $h.extra = $Extra }
    return [pscustomobject]$h
}

function Search-WingetAdd {
    param($Query)
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { return @() }
    $lines = & winget search $Query --accept-source-agreements --source winget 2>$null
    $results = @()
    foreach ($line in $lines) {
        if ("$line" -match '^\s*-+\s*$') { continue }
        if ("$line" -match '^Name\s+Id\s+Version') { continue }
        $f = "$line" -split '\s{2,}'
        if ($f.Count -ge 2 -and $f[0].Trim() -and $f[1].Trim()) {
            $ver = if ($f.Count -ge 3) { $f[2].Trim() } else { '' }
            $results += [pscustomobject]@{ Name = $f[0].Trim(); Package = $f[1].Trim(); Version = $ver }
        }
    }
    $exact = $results | Where-Object { $_.Package -ieq $Query -or $_.Name -ieq $Query } | Select-Object -First 1
    if ($exact) {
        $results = @($exact) + @($results | Where-Object { $_.Package -ne $exact.Package })
    }
    return @($results | Select-Object -First 8)
}

function Test-AddDuplicate {
    param($Capability, $Name, $MacType, $MacPkg, $LinType, $LinPkg, $WinType, $WinPkg)
    Load-CatalogData
    foreach ($it in $Script:CatalogIndex.Values) {
        if ($it.capability -eq $Capability) { return "$Capability already exists." }
        if ($it.name -ieq $Name) { return "$Name already exists as $($it.capability)." }
        if ($WinPkg -and $WinType -ne 'na' -and $it.install.windows.type -eq $WinType -and $it.install.windows.package -eq $WinPkg) {
            return "Windows package '$WinPkg' already belongs to $($it.capability)."
        }
        if ($MacPkg -and $MacType -ne 'na' -and $it.install.macos.type -eq $MacType -and $it.install.macos.package -eq $MacPkg) {
            return "macOS package '$MacPkg' already belongs to $($it.capability)."
        }
        if ($LinPkg -and $LinType -ne 'na' -and $it.install.linux.type -eq $LinType -and $it.install.linux.package -eq $LinPkg) {
            return "Linux package '$LinPkg' already belongs to $($it.capability)."
        }
    }
    return ''
}

function Invoke-Add {
    param($Query, $Source, $Type, $Package)
    Load-CatalogData

    $macType = 'na'; $macPkg = ''; $linType = 'na'; $linPkg = ''; $winType = 'na'; $winPkg = ''
    $name = ''; $desc = ''; $version = ''
    $multi = $false; $extras = ''

    if ($Type -or $Package) {
        if (-not $Type -or -not $Package) {
            Fail 'Manual add needs both -Type and -Package.'
            return $false
        }
        $name = if ($Query) { $Query } else { $Package }
        $desc = $name
        if ($Type -eq 'winget') { $winType = 'winget'; $winPkg = $Package }
        elseif ($Type -eq 'brew' -or $Type -eq 'cask') { $macType = $Type; $macPkg = $Package }
        elseif ($Type -eq 'apt' -or $Type -eq 'snap') { $linType = $Type; $linPkg = $Package }
        else { Warn "Unsupported -Type '$Type' for --add."; return $false }
    }
    else {
        if (-not $Query) { Fail '-Add needs a tool or package name.'; return $false }
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
            Fail 'winget not found. Install App Installer or use -Type/-Package manually.'
            return $false
        }
        Info "Searching winget for '$Query'..."
        $results = Search-WingetAdd $Query
        if ($results.Count -eq 0) {
            Fail "No package found for '$Query'."
            Step 'Try a different name, or use -Type/-Package to add it manually.'
            return $false
        }
        $pick = $null
        if ($results.Count -eq 1) {
            $pick = $results[0]
            if (-not $Script:AssumeYes) {
                $ok = Read-Host "  Use winget package '$($pick.Package)' ($($pick.Version))? [Y/n]"
                if ($ok -and $ok -notmatch '^[Yy]') { Info 'Cancelled.'; return $false }
            }
        }
        elseif ($Script:AssumeYes) {
            $pick = $results | Where-Object { $_.Package -ieq $Query -or $_.Name -ieq $Query } | Select-Object -First 1
            if (-not $pick) {
                Fail "Multiple matches for '$Query'; rerun without -Yes or use -Type/-Package."
                return $false
            }
        }
        else {
            Write-Host ''
            Write-Host "  Found $($results.Count) matches for '$Query':"
            Write-Host ''
            for ($i = 0; $i -lt $results.Count; $i++) {
                Write-Host ('  {0,2}  {1,-24} {2,-12} {3}' -f ($i + 1), $results[$i].Package, $results[$i].Version, $results[$i].Name)
            }
            while ($true) {
                $choice = Read-Host "  Choose 1-$($results.Count), or q to cancel"
                if ($choice -eq 'q') { Info 'Cancelled.'; return $false }
                if ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $results.Count) {
                    $pick = $results[[int]$choice - 1]
                    break
                }
                Warn "Enter a number from 1 to $($results.Count)."
            }
        }

        $name = $pick.Name
        $version = $pick.Version
        $desc = $name
        $show = & winget show --id $pick.Package --exact --accept-source-agreements 2>$null
        $line = $show | Where-Object { "$_" -match '^Description:\s*(.+)$' } | Select-Object -First 1
        if ($line -and "$line" -match '^Description:\s*(.+)$') { $desc = $Matches[1].Trim() }
        $winType = 'winget'
        $winPkg = $pick.Package
    }

    $slug = ($name.ToLower() -replace '[^a-z0-9._-]', '-')
    $area = Get-AddArea $name
    $capability = "$area.$slug"
    $phase = 11
    $tier = '3'
    $size = 5
    $check = "cmd:$name"
    $checkWindows = if ($winType -eq 'na') { 'na' } else { $check }

    $dup = Test-AddDuplicate $capability $name $macType $macPkg $linType $linPkg $winType $winPkg
    if ($dup) { Fail $dup; return $false }

    while ($true) {
        Write-Host ''
        Write-Host "  Add `"$name`"?`n"
        Write-Host "    1  capability   $capability"
        Write-Host "    2  phase        $phase"
        Write-Host "    3  tier         $tier"
        Write-Host "    4  size_mb      $size"
        Write-Host "    5  description  $desc"
        Write-Host "    6  check        $check"
        Write-Host "    7  macOS        ${macType}:${macPkg}"
        Write-Host "    8  Linux        ${linType}:${linPkg}"
        Write-Host "    9  Windows      ${winType}:${winPkg}"
        Write-Host "   10  multiple_versions  $multi"
        if ($multi -and $extras) { Write-Host "   11  extra versions      $extras" }
        Write-Host ''
        if ($Script:AssumeYes) { break }
        $choice = Read-Host '  Enter = save   e = edit   q = cancel'
        if ($choice -eq '' ) { break }
        if ($choice -eq 'q') { Info 'Cancelled.'; return $false }
        $field = Read-Host '  Edit which field (1-11)'
        switch ($field) {
            '1' { $v = Read-Host "  capability [$capability]"; if ($v) { $capability = $v } }
            '2' { $v = Read-Host "  phase [$phase]"; if ($v) { $phase = $v } }
            '3' { $v = Read-Host "  tier [$tier]"; if ($v) { $tier = $v } }
            '4' { $v = Read-Host "  size_mb [$size]"; if ($v) { $size = $v } }
            '5' { $v = Read-Host "  description [$desc]"; if ($v) { $desc = $v } }
            '6' { $v = Read-Host "  check [$check]"; if ($v) { $check = $v } }
            '7' { $v = Read-Host "  macOS type:package [${macType}:${macPkg}]"; if ($v -match '^([^:]+):(.*)$') { $macType = $Matches[1]; $macPkg = $Matches[2] } }
            '8' { $v = Read-Host "  Linux type:package [${linType}:${linPkg}]"; if ($v -match '^([^:]+):(.*)$') { $linType = $Matches[1]; $linPkg = $Matches[2] } }
            '9' { $v = Read-Host "  Windows type:package [${winType}:${winPkg}]"; if ($v -match '^([^:]+):(.*)$') { $winType = $Matches[1]; $winPkg = $Matches[2] } }
            '10' {
                $v = Read-Host '  Support multiple versions? [y/N]'
                if ($v -match '^[Yy]') {
                    $multi = $true
                    $extras = Read-Host '  Extra package ids/versions for Windows, comma-separated'
                }
                else { $multi = $false; $extras = '' }
            }
            '11' { $v = Read-Host "  extra versions [$extras]"; if ($v) { $extras = $v } }
            default { Warn 'Choose 1-11.' }
        }
    }

    if ($phase -notmatch '^\d+$' -or [int]$phase -lt 1 -or [int]$phase -gt 11) { Fail 'phase must be 1-11'; return $false }
    if ($tier -notmatch '^(req|[1-4])$') { Fail 'tier must be req or 1-4'; return $false }
    if ($size -notmatch '^\d+$') { Fail 'size_mb must be a number'; return $false }
    if ($capability -notmatch '^[a-z0-9._-]+\.[a-z0-9._-]+$') { Fail 'capability must look like area.tool'; return $false }
    $dup = Test-AddDuplicate $capability $name $macType $macPkg $linType $linPkg $winType $winPkg
    if ($dup) { Fail $dup; return $false }

    $winEntry = New-InstallEntry $winType $winPkg ''
    $extraList = @($extras -split '[,\s]+' | Where-Object { $_ })
    if ($multi -and $extraList.Count -gt 0) {
        $winEntry | Add-Member -NotePropertyName extras -NotePropertyValue $extraList
    }
    $item = [pscustomobject]@{
        capability  = $capability
        name        = $name
        size_mb     = [int]$size
        description = $desc
        tier        = "$tier"
        check       = $check
        install     = [pscustomobject]@{
            macos   = New-InstallEntry $macType $macPkg ''
            linux   = New-InstallEntry $linType $linPkg ''
            windows = $winEntry
        }
    }
    if ($checkWindows -ne $check) {
        $item | Add-Member -NotePropertyName check_windows -NotePropertyValue $checkWindows
    }
    if ($multi) {
        $item | Add-Member -NotePropertyName multiple_versions -NotePropertyValue $true
    }

    if ($Script:DryRun) {
        Write-Host ($item | ConvertTo-Json -Depth 10)
        Info 'Dry run: catalog.json was not changed.'
        return $true
    }

    $phaseObj = $Script:PhaseIndex[[int]$phase]
    if (-not $phaseObj) { Fail "No phase $phase in catalog.json"; return $false }
    $phaseObj.items = @($phaseObj.items) + $item
    $json = $Script:Catalog | ConvertTo-Json -Depth 20
    Write-TextFile $Script:CatalogFile (($json -replace "`r", '') -split "`n")
    $Script:Catalog = $null
    Load-CatalogData
    Success "Added $capability to phase $phase."
    Step 'Run make catalog to refresh docs/catalog.md.'
    return $true
}

# -- Phase screen ------------------------------------------------------------
function Show-Keys {
    param($Mode = 'install')
    Write-Host '  Add items    type the numbers:   3   -   3 7   -   3,7' -ForegroundColor DarkGray
    Write-Host '  Remove one   minus in front:     -3' -ForegroundColor DarkGray
    if ($Mode -eq 'update') {
        Write-Host '  all = everything   -   none = nothing   -   enter = update the ticked ones' -ForegroundColor DarkGray
        Write-Host '  ? = help   -   q = quit without changing anything' -ForegroundColor DarkGray
    }
    else {
        Write-Host '  all = everything   -   none = nothing   -   enter = install the ticked ones' -ForegroundColor DarkGray
        if ($Script:DryRun) {
            Write-Host '  skip = skip this phase   -   ? = help   -   q = quit without saving' -ForegroundColor DarkGray
        }
        else {
            Write-Host '  skip = skip this phase   -   ? = help   -   q = save and quit' -ForegroundColor DarkGray
        }
    }
    Write-Host ''
}

function Show-Phase {
    param($p)
    Write-Host ''
    Rule
    Write-Host "  Phase $p of 11 - $(Get-PhaseTitle $p)" -ForegroundColor Cyan
    Rule
    Write-Host "  $(Get-PhaseOutcome $p)" -ForegroundColor DarkGray
    Write-Host ''

    $selectedCount = 0
    $selectedMB = 0
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        $it = $Script:Cat[$i]
        $idx = $i + 1
        $r = Resolve-Capability $it.Capability
        $type = $r[0]
        $pkg = $r[1]

        $box = '[ ] '
        $colour = 'DarkGray'
        if ($type -eq 'na') { $box = '[--]' }
        elseif ($Script:Inst[$i] -eq 1) { $box = '[ok]'; $colour = 'Green' }
        elseif ($Script:Sel[$i] -eq 1) { $box = '[x] '; $colour = 'Cyan' }

        if ($type -ne 'na' -and $Script:Inst[$i] -ne 1 -and $Script:Sel[$i] -eq 1) {
            $selectedCount++
            $selectedMB += $it.SizeMB
        }

        $tierLabel = if ($it.Tier -eq 'req') { 'REQUIRED' } else { '' }
        $size = Get-HumanMB $it.SizeMB
        $suffix = if ($type -eq 'na') { '  (not on Windows)' } else { '' }
        $pin = Get-Pin $it.Capability
        $shownName = if ($pin) { "$($it.Name) [$pin]" } else { $it.Name }

        Write-Host ('  {0,2} {1} {2,-28} {3,-9} {4,8}  {5}{6}' -f $idx, $box, $shownName, $tierLabel, $size, $it.Description, $suffix) -ForegroundColor $colour
    }

    Write-Host ''
    Write-Host '  [ok] installed   [x] will install   [ ] skipped   [--] not on this OS' -ForegroundColor DarkGray
    Write-Host ''
    Show-Keys 'install'
    Write-Host ("  Selected $selectedCount item(s), about $(Get-HumanMB $selectedMB)")
    Write-Host ''
}

function Select-Numbers {
    param($inputText)
    foreach ($tok in ($inputText -split '[,\s]+' | Where-Object { $_ })) {
        $want = $true
        if ($tok.StartsWith('-') -or $tok.StartsWith('!')) { $want = $false; $tok = $tok.Substring(1) }
        if ($tok -notmatch '^\d+$') { Warn "'$tok' is not a number, try 3, or 3 7, or -3 to remove"; continue }
        $n = [int]$tok - 1
        if ($n -lt 0 -or $n -ge $Script:Cat.Count) { Warn "There is no item $tok"; continue }
        if ($Script:Inst[$n] -eq -1) { Info "Item $tok is not available on Windows"; continue }
        if ($want -and $Script:Inst[$n] -eq 1) { Info "Item $tok is already installed"; continue }
        if ($want) { $Script:Sel[$n] = 1 } else { $Script:Sel[$n] = 0 }
    }
}

function Set-All {
    param($want)
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        if ($Script:Inst[$i] -ne 0) { continue }
        if ($Script:ItemFilterGiven -and -not ($Script:ItemFilter -contains $Script:Cat[$i].Capability)) { continue }
        $Script:Sel[$i] = $want
    }
}

function Ensure-PhaseDeps {
    $wantPython = $false
    $wantNode = $false
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        if ($Script:Sel[$i] -ne 1) { continue }
        switch ($Script:Cat[$i].Capability) {
            'lang.python' { $wantPython = $true }
            'lang.node'   { $wantNode = $true }
        }
    }
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        if ($Script:Inst[$i] -ne 0) { continue }
        $cap = $Script:Cat[$i].Capability
        if ($wantPython -and $cap -eq 'lang.uv') { $Script:Sel[$i] = 1 }
        if ($wantNode -and $cap -eq 'lang.fnm') { $Script:Sel[$i] = 1 }
    }
}

function Set-SkipList {
    param($p)
    $skips = @()
    # Only remember items the user actively removed. Anything merely out of
    # scope for the current preset is left out, so raising the preset later
    # can still pick it up.
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        if ($Script:Inst[$i] -eq 0 -and $Script:Sel[$i] -eq 0 -and $Script:DefaultSel[$i] -eq 1) {
            $skips += $Script:Cat[$i].Capability
        }
    }
    Set-Skips $p ($skips -join ',')
}

function Invoke-Phase {
    param($p)
    Get-Catalog $p | Out-Null
    if ($Script:Cat.Count -eq 0) { return }

    $Script:Sel = @()
    $Script:Inst = @()
    $Script:DefaultSel = @()
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        $it = $Script:Cat[$i]
        $r = Resolve-Capability $it.Capability
        $type = $r[0]
        $pkg = $r[1]
        if ($type -eq 'na' -or $it.Check -eq 'na') {
            $Script:Inst += -1
            $Script:Sel += 0
            $Script:DefaultSel += 0
        }
        elseif (Test-Check $it.Check $type $pkg $it.Capability) {
            $Script:Inst += 1
            $Script:Sel += 0
            $Script:DefaultSel += 0
        }
        else {
            $Script:Inst += 0
            if ($Script:ItemFilterGiven) {
                if ($Script:ItemFilter -contains $it.Capability) { $Script:Sel += 1 } else { $Script:Sel += 0 }
            }
            elseif ($Script:Overrides.ContainsKey($it.Capability)) { $Script:Sel += $Script:Overrides[$it.Capability] }
            elseif (Test-Skipped $p $it.Capability) { $Script:Sel += 0 }
            elseif (Test-TierIncluded $it.Tier) { $Script:Sel += 1 }
            else { $Script:Sel += 0 }
            $Script:DefaultSel += $Script:Sel[$i]
        }
    }

    $count = 0
    $total = 0
    while ($true) {
        Ensure-PhaseDeps
        if (-not $Script:AssumeYes) {
            Show-Phase $p
            $answer = Read-Host '  >'
            $a = "$answer".Trim().ToLower()
            if ($a -ne '') {
                if ($a -eq 'all' -or $a -eq 'a') { Set-All 1 }
                elseif ($a -eq 'none' -or $a -eq 'n') { Set-All 0 }
                elseif ($a -eq 'skip' -or $a -eq 's') {
                    Info 'Skipping this whole phase'
                    Set-SkipList $p
                    Set-PhaseStatus $p 'SKIPPED'
                    return
                }
                elseif ($a -eq '?' -or $a -eq 'help') { Show-PhaseHelp }
                elseif ($a -eq 'q' -or $a -eq 'quit') {
                    if ($Script:DryRun) {
                        Info 'Dry run: nothing was saved. Run again without -DryRun to apply it.'
                    }
                    else {
                        Info 'Progress saved. Run devsetup.ps1 again to carry on.'
                    }
                    Write-RunLog 'quit by user'
                    exit 0
                }
                else { Select-Numbers $answer }
                continue
            }
        }

        $count = 0
        $total = 0
        for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
            if ($Script:Inst[$i] -eq 0 -and $Script:Sel[$i] -eq 1) { $count++; $total += $Script:Cat[$i].SizeMB }
        }
        if ($count -gt 0) { break }

        if ($Script:ItemFilterGiven) {
            $inPhase = $false
            for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
                if ($Script:ItemFilter -contains $Script:Cat[$i].Capability) { $inPhase = $true; break }
            }
            if (-not $inPhase) {
                Info 'No -Items entry belongs to this phase.'
                Set-SkipList $p
                Set-PhaseStatus $p 'DONE'
                return
            }
        }

        # Distinguish "already complete for this preset" from "you cleared it".
        $installable = $false
        $inPhase = $false
        for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
            $cap = $Script:Cat[$i].Capability
            if ($Script:ItemFilterGiven) {
                if ($Script:ItemFilter -contains $cap) {
                    $inPhase = $true
                    if ($Script:Inst[$i] -eq 0) { $installable = $true; break }
                }
            }
            elseif ($Script:Inst[$i] -eq 0 -and (Test-TierIncluded $Script:Cat[$i].Tier)) {
                $installable = $true; break
            }
        }
        if ($Script:ItemFilterGiven -and (-not $inPhase)) {
            Info 'No -Items entry belongs to this phase.'
            Set-SkipList $p
            Set-PhaseStatus $p 'DONE'
            return
        }
        if (-not $installable) {
            Success 'Everything in this phase is already installed.'
            Set-SkipList $p
            Set-PhaseStatus $p 'DONE'
            return
        }

        if ($Script:AssumeYes) {
            Info 'Nothing to install in this phase.'
            Set-SkipList $p
            Set-PhaseStatus $p 'DONE'
            return
        }

        Warn 'Nothing is selected.'
        $go = Read-Host '  Skip this phase and remember that? [y/N]'
        if ($go -match '^[Yy]') {
            Set-SkipList $p
            Set-PhaseStatus $p 'SKIPPED'
            return
        }
    }

    if (-not $Script:AssumeYes) {
        for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
            if ($Script:Inst[$i] -ne 0 -or $Script:Sel[$i] -ne 1) { continue }
            $it = $Script:Cat[$i]
            if (-not (Test-VersionedCapability $it.Capability)) { continue }
            if (-not (Test-PinFromCli $it.Capability)) {
                $cur = Get-Pin $it.Capability
                if (-not $cur) { $cur = Get-PinDefault $it.Capability }
                Write-Host ''
                Write-Host "  $($it.Name)" -ForegroundColor White
                $v = Read-Host "  Version [$cur]"
                if ([string]::IsNullOrWhiteSpace($v)) { $v = $cur }
                if (Test-PinValue $it.Capability $v) { Set-Pin $it.Capability $v }
                else { Warn "Keeping $cur for $($it.Capability)" }
            }
            if (-not (Test-ExtraFromCli $it.Capability)) {
                $more = Read-Host "  Add another $($it.Name) version? [y/N]"
                if ($more -match '^[Yy]') {
                    $xv = Read-Host '  Additional version(s), comma-separated'
                    if ($xv) { Set-Extra $it.Capability $xv }
                }
            }
        }
        $go = Read-Host ("  Install {0} item(s), about {1}? [Y/n]" -f $count, (Get-HumanMB $total))
        if ($go -and $go -notmatch '^[Yy]') {
            Info 'Skipped.'
            Set-SkipList $p
            Set-PhaseStatus $p 'SKIPPED'
            return
        }
    }

    $done = 0
    $failed = $false
    for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
        if ($Script:Inst[$i] -eq 0 -and $Script:Sel[$i] -eq 1) {
            $it = $Script:Cat[$i]
            $done++
            Write-Host ''
            Write-Host "  ($done/$count) $($it.Name)" -ForegroundColor White
            if (-not (Install-Capability $it.Capability $it.Name)) {
                $failed = $true
                $Script:Failures += $it.Capability
            }
            else {
                $extrasOk = Install-Extras $it.Capability
                if (-not $extrasOk) {
                    $failed = $true
                    $Script:Failures += "$($it.Capability) (extra version)"
                }
                if (-not $Script:DryRun) {
                    if ($extrasOk -and $it.PostInstall) {
                        Invoke-PostInstall $it.PostInstall $it.Name
                    }
                    $r = Resolve-Capability $it.Capability
                    if ($it.Capability -eq 'git.identity' -and ($Script:NeedsInput -contains 'Git identity')) {
                        continue
                    }
                    if ($r[0] -ne 'na' -and $r[0] -ne 'manual' -and $it.Check -ne 'never' -and $it.Check -ne 'na') {
                        Update-SessionPath
                        if (-not (Test-Check $it.Check $r[0] $r[1] $it.Capability)) {
                            Warn "$($it.Name) reported success, but the check still fails"
                            $failed = $true
                            $Script:Failures += "$($it.Capability) (installed but not detected)"
                        }
                        else {
                            $Script:State["INSTALLED_$($it.Capability)"] = '1'
                            Save-State
                        }
                    }
                }
            }
        }
    }

    Set-SkipList $p
    if ($failed) {
        Set-PhaseStatus $p 'FAILED'
        Warn 'Some items failed. They stay selected, so re-running retries them.'
    }
    else {
        Set-PhaseStatus $p 'DONE'
        Success "Phase $p finished."
    }
}

function Show-PhaseHelp {
    Write-Host ''
    Write-Host '  How this screen works'
    Write-Host ''
    Write-Host '    3          add item 3 to the list'
    Write-Host '    3 7        add both'
    Write-Host '    3,7        same thing'
    Write-Host '    -3         remove item 3 from the list'
    Write-Host '    all        select everything that is not installed yet'
    Write-Host '    none       clear the whole list'
    Write-Host '    skip       skip this entire phase and remember that'
    Write-Host '    ?          this text'
    if ($Script:DryRun) {
        Write-Host '    q          quit without saving'
    }
    else {
        Write-Host '    q          save and quit; run again to continue'
    }
    Write-Host '    enter      install what is ticked'
    Write-Host ''
    Write-Host '  Anything already installed shows [ok] and is never touched again.'
    Write-Host ''
}

# -- Presets -----------------------------------------------------------------
function Set-PresetLevel {
    param($name)
    switch ($name) {
        'starter'  { $Script:PresetLevel = 1 }
        'standard' { $Script:PresetLevel = 2 }
        'full'     { $Script:PresetLevel = 3 }
        'ai'       { $Script:PresetLevel = 4 }
        'custom'   { $Script:PresetLevel = 0 }
        default    { $Script:PresetLevel = 2 }
    }
}

function Select-Preset {
    Write-Host ''
    Rule
    Write-Host '  How much do you want?' -ForegroundColor Cyan
    Rule
    Write-Host '  You can still change every single item afterwards.' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   1  Starter     ~3.5 GB   essentials only, best for a first machine'
    Write-Host '   2  Standard    ~7 GB     adds Java, databases, an IDE   (recommended)' -ForegroundColor Green
    Write-Host '   3  Full        ~9 GB     everything except local AI models'
    Write-Host '   4  AI          ~16 GB    Standard plus local language models'
    Write-Host '   5  Custom      pick every item yourself'
    Write-Host ''
    $c = Read-Host '  Choose [1-5, enter = 2]'
    switch ("$c") {
        '1' { $Script:PresetName = 'starter' }
        '2' { $Script:PresetName = 'standard' }
        '3' { $Script:PresetName = 'full' }
        '4' { $Script:PresetName = 'ai' }
        '5' { $Script:PresetName = 'custom' }
        default { $Script:PresetName = 'standard' }
    }
    Set-PresetLevel $Script:PresetName
    if (-not $Script:DryRun) { $Script:State['PRESET'] = $Script:PresetName; Save-State }
}

# -- Phase 0 -----------------------------------------------------------------
function Invoke-Preflight {
    Header 'Phase 0 - Ready to install'

    $free = 0
    try { $free = [math]::Round((Get-PSDrive ((Get-Location).Drive.Name)).Free / 1GB, 1) } catch { $free = -1 }
    Info "System:   Windows $([System.Environment]::OSVersion.Version) on $env:PROCESSOR_ARCHITECTURE"
    Info "Free disk: $free GB"
    if ($Script:DryRun -or $Script:ReadOnly) {
        Info 'Log:      (dry run - no log written)'
        Info 'Progress: (dry run - progress not saved)'
    }
    else {
        Info "Log:      $Script:LogFile"
        Info "Progress: $Script:StateFile"
    }

    if ($free -lt 15) {
        Warn 'Less than 15 GB free. A Standard install needs about 7 GB plus room to work.'
    }

    if ($Script:DryRun) {
        Info '[dry-run] winget checks and any missing prerequisites'
        Set-PhaseStatus 0 'DONE'
        return
    }

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Warn 'winget is missing. Install App Installer from the Microsoft Store, then run again.'
        Fail 'Phase 0 cannot continue.'
        exit 3
    }
    Success 'winget present.'

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Info 'Git is required before anything else can be installed.'
        if (-not (Install-Winget 'Git.Git' 'Git')) {
            Fail 'Git could not be installed.'
            exit 3
        }
        Update-SessionPath
    }
    Success 'Phase 0 complete, this machine can install things now.'
    Set-PhaseStatus 0 'DONE'
}

# -- Status, audit, health ---------------------------------------------------
function Show-Status {
    Write-Host ''
    Rule
    Write-Host "  Progress   preset: $($Script:PresetName)   Windows" -ForegroundColor Cyan
    Rule
    for ($p = 0; $p -le 11; $p++) {
        $st = Get-PhaseStatus $p
        $colour = 'DarkGray'
        $label = '--  '
        if ($st -eq 'DONE')    { $colour = 'Green';   $label = 'ok  ' }
        if ($st -eq 'FAILED')  { $colour = 'Red';     $label = 'fail' }
        if ($st -eq 'SKIPPED') { $colour = 'DarkGray';$label = 'skip' }
        $shown = $st
        if ($p -eq 11) {
            Get-Catalog 11 | Out-Null
            if ($Script:Cat.Count -eq 0) { $shown = 'EMPTY'; $colour = 'DarkGray'; $label = '--  ' }
        }
        Write-Host ('  {0}  {1,-2}  {2,-34} {3}' -f $label, $p, (Get-PhaseTitle $p), $shown) -ForegroundColor $colour
    }
    Write-Host ''
}

function Invoke-Audit {
    $ok = 0; $missing = 0; $skipped = 0; $na = 0
    Write-Host ''
    Rule
    Write-Host ("  Audit of this machine   Windows   {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm')) -ForegroundColor Cyan
    Rule
    for ($p = 1; $p -le 11; $p++) {
        Get-Catalog $p | Out-Null
        Write-Host ''
        Write-Host "  $p. $(Get-PhaseTitle $p)" -ForegroundColor White
        foreach ($it in $Script:Cat) {
            if ($Script:ItemFilterGiven -and -not ($Script:ItemFilter -contains $it.Capability)) { continue }
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na' -or $it.Check -eq 'na') {
                $na++
                Write-Host ("       -- {0,-28} not on this OS" -f $it.Name) -ForegroundColor DarkGray
            }
            $isRuntime = $it.Capability -in @('lang.python', 'lang.node', 'lang.java')
            $vinfo = ''
            if ($isRuntime) {
                $vinfo = "  [versions: $(Get-RuntimeVersions $it.Capability); $(Get-RuntimeVersionInfo $it.Capability)]"
            }
            if (Test-Check $it.Check $r[0] $r[1] $it.Capability) {
                $ok++
                Write-Host ("       ok {0,-28} installed{1}" -f $it.Name, $vinfo) -ForegroundColor Green
            }
            elseif (Test-Skipped $p $it.Capability) {
                $skipped++
                Write-Host ("       -- {0,-28} skipped by you" -f $it.Name) -ForegroundColor DarkGray
            }
            else {
                $missing++
                $missingInfo = if ($isRuntime) { "  ($(Get-RuntimeVersionInfo $it.Capability))" } else { '' }
                Write-Host ("       .. {0,-28} missing{1}" -f $it.Name, $missingInfo) -ForegroundColor Yellow
            }
        }
    }
    Write-Host ''
    Rule
    Write-Host "  installed $ok   missing $missing   skipped $skipped   unavailable $na"
    Write-Host '  Fix the missing ones by re-running devsetup.ps1'
    Rule
    Write-Host ''
}

function Invoke-Health {
    $grandOk = 0; $grandTotal = 0
    Write-Host ''
    Rule
    Write-Host '  Health of this machine' -ForegroundColor Cyan
    Rule
    for ($p = 1; $p -le 11; $p++) {
        Get-Catalog $p | Out-Null
        $ok = 0; $total = 0
        foreach ($it in $Script:Cat) {
            if ($Script:ItemFilterGiven -and -not ($Script:ItemFilter -contains $it.Capability)) { continue }
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na' -or $it.Check -eq 'na' -or $it.Check -eq 'never') { continue }
            if (Test-Skipped $p $it.Capability) { continue }
            $total++
            if (Test-Check $it.Check $r[0] $r[1] $it.Capability) { $ok++ }
        }
        $grandOk += $ok; $grandTotal += $total
        if ($total -eq 0) { continue }
        $text = if ($ok -eq $total) { 'ok' } else { "$ok/$total" }
        $colour = if ($ok -eq $total) { 'Green' } else { 'Yellow' }
        Write-Host ('   {0,-2} {1,-34} {2}' -f $p, (Get-PhaseTitle $p), $text) -ForegroundColor $colour
    }
    Write-Host ''
    Write-Host "  $grandOk of $grandTotal checked items are installed."
    Rule
}

function Invoke-Verify {
    for ($p = 1; $p -le 11; $p++) {
        if ((Get-PhaseStatus $p) -ne 'DONE') { continue }
        Get-Catalog $p | Out-Null
        $stale = $false
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na' -or $it.Check -eq 'never' -or $it.Check -eq 'na') { continue }
            if (Test-Skipped $p $it.Capability) { continue }
            # Out of scope for the current preset means "not yet", not "missing".
            if (-not (Test-TierIncluded $it.Tier)) { continue }
            if (-not (Test-Check $it.Check $r[0] $r[1] $it.Capability)) { $stale = $true; break }
        }
        if ($stale) {
            Set-PhaseStatus $p 'PENDING'
            Warn "Phase $p was marked done but something is missing, queued again."
        }
    }
}

# -- Profile export / import -------------------------------------------------
function Invoke-Export {
    param($Path)
    if (-not $Path) { $Path = $Script:ProfileFile }
    if ($Script:DryRun) {
        Info "[dry-run] would write a profile to $Path"
        Step 'Nothing was written.'
        return $true
    }
    $lines = @(
        '# devsetup profile v1',
        "# os`tWindows",
        "# preset`t$($Script:PresetName)",
        "# created`t$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        "# ver`t$($Script:Version)",
        'capability`tselected`tversion`textras'
    )
    for ($p = 1; $p -le 11; $p++) {
        Get-Catalog $p | Out-Null
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            $v = '0'
            if ($r[0] -eq 'na' -or $it.Check -eq 'na') { $v = '0' }
            elseif (Test-Check $it.Check $r[0] $r[1] $it.Capability) { $v = '1' }
            elseif (Test-Skipped $p $it.Capability) { $v = '0' }
            elseif (Test-TierIncluded $it.Tier) { $v = '1' }
            $pin = Get-Pin $it.Capability
            $extras = Get-Extra $it.Capability
            $lines += "$($it.Capability)`t$v`t$pin`t$extras"
        }
    }
    Write-TextFile $Path $lines
    Success "Profile written to $Path"
    Step 'Apply it on another machine with: devsetup.ps1 -Import <file>'
    return $true
}

function Invoke-ImportProfile {
    param($Path)
    if (-not (Test-Path $Path)) { Fail "No such profile: $Path"; return $false }
    $count = 0
    foreach ($line in (Get-Content $Path)) {
        $line = $line.TrimStart([char]0xFEFF)
        if ($line -match '^capability') { continue }
        if ($line -match '^#') { continue }
        if ($line -match '^([^\t]+)\t([01])(?:\t([^\t]*))?(?:\t(.*))?$') {
            $orig = $Matches[1]
            $cap = ConvertTo-CanonicalCapability $orig
            $Script:Overrides[$cap] = [int]$Matches[2]
            $ver = ''
            if ($Matches.Count -gt 3 -and $Matches[3]) { $ver = $Matches[3].Trim() }
            $extras = ''
            if ($Matches.Count -gt 4 -and $Matches[4]) { $extras = $Matches[4].Trim() }
            if (-not $ver) {
                switch ($orig) {
                    'lang.python312' { $ver = '3.12' }
                    'lang.node22'    { $ver = '22' }
                    'lang.java21'    { $ver = '21' }
                }
            }
            if ($ver -and (Test-PinValue $cap $ver)) { Set-Pin $cap $ver }
            if ($extras) { Set-Extra $cap $extras }
            $count++
        }
    }
    Success "Loaded $count choices from $Path"
    Step 'Those choices now override the preset for this run.'
    return $true
}

# -- Project check -----------------------------------------------------------
function Invoke-ProjectCheck {
    param($Dir)
    if (-not $Dir) { $Dir = '.' }
    Write-Host ''
    Rule
    Write-Host "  What this project needs   $Dir" -ForegroundColor Cyan
    Rule

    $need = @()
    $nodePinned = ''
    $nodeEngines = ''
    $pyPinned = ''
    $pyRequires = ''
    $nvmrc = Join-Path $Dir '.nvmrc'
    if (Test-Path $nvmrc) {
        $nodePinned = (Get-Content $nvmrc -ErrorAction SilentlyContinue | Select-Object -First 1).Trim() -replace '^v', ''
        Step "Node pinned to $nodePinned by .nvmrc"
    }
    $pkgFile = Join-Path $Dir 'package.json'
    if (Test-Path $pkgFile) {
        Step 'Node project detected (package.json)'
        $need += 'lang.fnm'
        if (-not $nodePinned) { $need += 'lang.node' }
        $pkgText = Get-Content $pkgFile -Raw -ErrorAction SilentlyContinue
        try {
            $pkgJson = $pkgText | ConvertFrom-Json
            if ($pkgJson.engines.node) { $nodeEngines = "$($pkgJson.engines.node)" }
        } catch { }
        if ($pkgText -match '"pnpm"') { $need += 'js.pnpm' }
        if ($pkgText -match '"typescript"') { $need += 'js.typescript' }
    }
    $pyVersionFile = Join-Path $Dir '.python-version'
    if (Test-Path $pyVersionFile) {
        $pyPinned = (Get-Content $pyVersionFile -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
        Step "Python pinned to $pyPinned by .python-version"
    }
    $pyproject = Join-Path $Dir 'pyproject.toml'
    if (Test-Path $pyproject) {
        Step 'Python project detected (pyproject.toml)'
        $need += 'lang.uv'
        if (-not $pyPinned) { $need += 'lang.python' }
        $pyText = Get-Content $pyproject -Raw -ErrorAction SilentlyContinue
        if ($pyText -match 'requires-python\s*=\s*"([^"]+)"') { $pyRequires = $Matches[1] }
    }
    if (Test-Path (Join-Path $Dir 'Dockerfile')) { Step 'Dockerfile found'; $need += 'ops.docker' }
    if ((Test-Path (Join-Path $Dir 'docker-compose.yml')) -or (Test-Path (Join-Path $Dir 'compose.yaml'))) { Step 'Docker Compose file found'; $need += 'ops.docker' }
    if (Test-Path (Join-Path $Dir '.git')) { Step 'Git repository'; $need += @('git.core','git.gh') }

    Write-Host ''
    if ($need.Count -eq 0 -and -not $nodePinned -and -not $nodeEngines -and -not $pyPinned -and -not $pyRequires) {
        Info 'Nothing recognised. This check knows package.json, pyproject.toml, .nvmrc, .python-version, Dockerfile and compose files.'
        return
    }

    $missing = 0
    foreach ($cap in ($need | Select-Object -Unique)) {
        $found = $false
        for ($p = 1; $p -le 11; $p++) {
            Get-Catalog $p | Out-Null
            $it = $Script:Cat | Where-Object { $_.Capability -eq $cap } | Select-Object -First 1
            if ($it) {
                $r = Resolve-Capability $cap
                if ($r[0] -ne 'na') { $found = Test-Check $it.Check $r[0] $r[1] $it.Capability }
                break
            }
        }
        if ($found) { Write-Host "  ok $cap" -ForegroundColor Green }
        else { Write-Host "  .. $cap  missing" -ForegroundColor Yellow; $missing++ }
    }

    if ($nodePinned) {
        $nodeList = if (Get-Command fnm -ErrorAction SilentlyContinue) { & fnm list 2>$null } else { @() }
        $pat = [regex]::Escape($nodePinned)
        if ($nodeList | Select-String -Pattern "v$pat([.][0-9]|\s|$)" -Quiet) {
            Write-Host "  ok Node $nodePinned (from .nvmrc)" -ForegroundColor Green
        }
        else {
            Write-Host "  .. Node $nodePinned (from .nvmrc)  missing" -ForegroundColor Yellow
            Step "Install it with: fnm install $nodePinned"
            $missing++
        }
    }
    if ($nodeEngines) {
        Step "Node engines.node: $nodeEngines"
        $pat = ([regex]::Match($nodeEngines, '\d+(\.\d+)*')).Value
        $nodeList = if (Get-Command fnm -ErrorAction SilentlyContinue) { & fnm list 2>$null } else { @() }
        if ($pat -and ($nodeList | Select-String -Pattern ("v" + [regex]::Escape($pat) + "([.][0-9]|\s|$)") -Quiet)) {
            Write-Host "  ok Node $pat (from engines.node)" -ForegroundColor Green
        }
        elseif ($pat) {
            Write-Host "  .. Node $pat (from engines.node)  missing" -ForegroundColor Yellow
            Step "Install it with: fnm install $pat"
            $missing++
        }
    }
    if ($pyPinned) {
        $found = $false
        if (Get-Command uv -ErrorAction SilentlyContinue) {
            & uv python find $pyPinned 2>$null | Out-Null
            $found = ($LASTEXITCODE -eq 0)
        }
        if ($found) { Write-Host "  ok Python $pyPinned (from .python-version)" -ForegroundColor Green }
        else {
            Write-Host "  .. Python $pyPinned (from .python-version)  missing" -ForegroundColor Yellow
            Step "Install it with: uv python install $pyPinned"
            $missing++
        }
    }
    if ($pyRequires) {
        Step "Python requires-python: $pyRequires"
        $pat = ([regex]::Match($pyRequires, '3\.\d+')).Value
        $found = $false
        if ($pat -and (Get-Command uv -ErrorAction SilentlyContinue)) {
            & uv python find $pat 2>$null | Out-Null
            $found = ($LASTEXITCODE -eq 0)
        }
        if ($pat -and $found) { Write-Host "  ok Python $pat (from requires-python)" -ForegroundColor Green }
        elseif ($pat) {
            Write-Host "  .. Python $pat (from requires-python)  missing" -ForegroundColor Yellow
            Step "Install it with: uv python install $pat"
            $missing++
        }
    }

    Write-Host ''
    if ($missing -eq 0) { Success 'This machine has everything the project asks for.' }
    else { Warn "$missing requirement(s) missing. Run devsetup.ps1 and tick them." }
    Write-Host ''
    return $missing
}

# -- Summary -----------------------------------------------------------------
function Show-Summary {
    Write-Host ''
    Rule
    if ($Script:DryRun) { Write-Host '  Dry run complete' -ForegroundColor Cyan }
    else { Write-Host '  Done' -ForegroundColor Cyan }
    Rule

    if ($Script:DryRun) {
        Write-Host '  Nothing was installed, changed or saved.' -ForegroundColor DarkGray
        Write-Host '  Run again without -DryRun to install the plan above.' -ForegroundColor DarkGray
        Write-Host ''
        return
    }

    Show-Status
    Invoke-Health

    if ($Script:Failures.Count -gt 0) {
        Write-Host '  These did not install. Re-run to retry them:' -ForegroundColor Yellow
        foreach ($f in $Script:Failures) { Write-Host "     - $f" }
        Write-Host ''
    }
    if ($Script:NeedsInput.Count -gt 0) {
        Write-Host '  These need a manual step and were left unchanged:' -ForegroundColor Yellow
        foreach ($n in $Script:NeedsInput) { Write-Host "     - $n" }
        Write-Host ''
    }

    Write-Host '  Next steps' -ForegroundColor White
    Write-Host "     1. Reload your shell:      . `$PROFILE"
    Write-Host '     2. Sign in to GitHub:      gh auth login'
    Write-Host '     3. Add your SSH key:       type %USERPROFILE%\.ssh\id_ed25519.pub'
    Write-Host '        paste it at https://github.com/settings/keys'
    Write-Host '     4. Start local databases:  cd $HOME\dev\data-stack; docker compose up -d'
    Write-Host '     5. Check this machine:     devsetup.ps1 -Audit'
    Write-Host ''
    if ($Script:Failures.Count -gt 0) {
        Write-RunLog 'setup finished with failures'
    }
    else {
        Write-RunLog 'setup complete'
    }
    Write-Host "  State: $Script:StateFile"
    Write-Host ''
}

# -- Setup driver ------------------------------------------------------------
# One answer for "did this setup run fail?", shared by the normal path and
# -Import so an imported run cannot exit 0 after a failed install.
function Get-SetupExitCode {
    if ($Script:Failures.Count -gt 0) { return 1 }
    for ($i = 0; $i -le 11; $i++) {
        if ((Get-PhaseStatus $i) -eq 'FAILED') { return 1 }
    }
    return 0
}

function Invoke-Setup {
    param([bool]$AskPreset)

    if ($AskPreset) { Select-Preset } else { Set-PresetLevel $Script:PresetName }
    Update-SessionPath
    # A phase marked done at starter is not done at full. Re-check before the
    # loop so raising the preset really installs the newly in-scope tools.
    Invoke-Verify

    if ((Get-PhaseStatus 0) -ne 'DONE') { Invoke-Preflight }
    else { Info 'Phase 0 already done.' }

    for ($p = 1; $p -le 11; $p++) {
        $st = Get-PhaseStatus $p
        if ($st -eq 'DONE' -or $st -eq 'SKIPPED') { continue }
        Invoke-Phase $p
    }

    Show-Summary
}

function Invoke-Reset {
    if ($Script:DryRun) { Info "[dry-run] would clear $Script:StateFile"; return }
    if (-not $Script:AssumeYes) {
        $a = Read-Host '  Forget all saved progress? Installed tools stay installed. [y/N]'
        if ($a -notmatch '^[Yy]') { Info 'Cancelled.'; return }
    }
    $Script:State = @{}
    Save-State
    Success 'Progress cleared. Nothing was uninstalled.'
}

function Show-Menu {
    Write-Host ''
    Rule
    Write-Host "  Developer machine setup   v$($Script:Version)" -ForegroundColor Cyan
    Write-Host '  Windows - PowerShell' -ForegroundColor DarkGray
    Rule
    Write-Host ''
    Write-Host '  What do you want to do?' -ForegroundColor White
    Write-Host ''
    Write-Host '   1  Set up this machine            guided, safe, recommended'
    Write-Host '   2  Check what is installed        read-only, changes nothing'
    Write-Host '   3  Update installed tools         pick which ones, no removals'
    Write-Host '   4  Finish or repair               retry what failed or was skipped'
    Write-Host '   5  Check project needs            run inside a repo'
    Write-Host '   6  Save my setup                  one file, for your next machine'
    Write-Host '   7  Apply a saved setup            from a profile file'
    Write-Host '   8  Advanced                       one phase, dry-run, reset'
    Write-Host ''
    $c = Read-Host '  Choose [1-8, enter = 1]'
    switch ("$c") {
        '1' { Invoke-Setup (-not $Script:PresetGiven) }
        '2' { Invoke-Audit }
        '3' { Invoke-UpdateMode | Out-Null }
        '4' { Invoke-Setup $false }
        '5' { $d = Read-Host '  Directory [.]'; Invoke-ProjectCheck $(if ($d) { $d } else { '.' }) | Out-Null }
        '6' { Invoke-Export $Script:ProfileFile | Out-Null }
        '7' {
            $f = Read-Host '  Profile file'
            if ($f -and (Invoke-ImportProfile $f)) { Invoke-Setup $false }
        }
        '8' { Show-Advanced }
        default { Invoke-Setup (-not $Script:PresetGiven) }
    }
}

function Show-Advanced {
    Write-Host ''
    Write-Host '   1  Dry run          show what would install'
    Write-Host '   2  One phase        run a single phase by number'
    Write-Host '   3  Status           phase progress'
    Write-Host '   4  Verify           re-check and fix stale progress'
    Write-Host '   5  Export profile'
    Write-Host '   6  Reset progress'
    Write-Host '   7  Update catalog versions'
    Write-Host '   8  Add a catalog item'
    Write-Host ''
    $c = Read-Host '  Choose'
    switch ("$c") {
        '1' { $Script:DryRun = $true; Invoke-Setup (-not $Script:PresetGiven) }
        '2' {
            $n = Read-Host '  Phase number (0-11)'
            if ($n -match '^\d+$' -and [int]$n -ge 0 -and [int]$n -le 11) {
                if ([int]$n -eq 0) {
                    Invoke-Preflight
                }
                else {
                    if ((Get-PhaseStatus 0) -ne 'DONE') { Invoke-Preflight }
                    Invoke-Phase ([int]$n)
                }
                Show-Status
            }
        }
        '3' { Show-Status }
        '4' { Invoke-Verify; Show-Status }
        '5' { Invoke-Export $Script:ProfileFile | Out-Null }
        '6' { Invoke-Reset }
        '7' { Invoke-SelfUpdate | Out-Null }
        '8' { $n = Read-Host '  Tool/package name'; if ($n) { Invoke-Add $n '' '' '' | Out-Null } }
        default { Info 'Nothing chosen.' }
    }
}

function Show-Help {
    @"
devsetup.ps1 $($Script:Version) - set up a Windows developer machine

USAGE
  devsetup.ps1                       guided setup (recommended)
  devsetup.ps1 -Preset starter       starter | standard | full | ai | custom
  devsetup.ps1 -Phase 3              run just one phase (0-11)
  devsetup.ps1 -Items a,b            only these capability keys
  devsetup.ps1 -Pin cap=version      pin runtimes; separate several with commas
  devsetup.ps1 -Extra cap=version    also install another runtime version
  devsetup.ps1 -Audit                what is installed, what is missing
  devsetup.ps1 -RevertPlan           print removal commands; nothing is removed
  devsetup.ps1 -Update               update installed tools, pick which ones
  devsetup.ps1 -SelfUpdate           refresh latest/stable versions in catalog.json
  devsetup.ps1 -Add <name>           search and add a tool to catalog.json
  devsetup.ps1 -Project <dir>        what does this repo need
  devsetup.ps1 -Export <file>        save your choices for another machine
  devsetup.ps1 -Import <file>        apply saved choices
  devsetup.ps1 -DryRun               show the plan, change nothing
  devsetup.ps1 -Status               phase progress
  devsetup.ps1 -Verify               re-check and fix stale progress
  devsetup.ps1 -Reset                forget everything and start over
  devsetup.ps1 -Yes                  no prompts, use the preset as-is
  devsetup.ps1 -Help                 this text

DEPENDENCIES
  jq is installed at startup when missing (winget install jqlang.jq), so the
  same machine is ready for the Bash entrypoints. -Help and -Reset stay offline.

READ-ONLY MODES
  -Help, -Audit, -Status, -Project, -RevertPlan and -DryRun never create state,
  a log or a profile. -Export writes the requested profile file (the default
  profile lives under the state directory); with -DryRun it writes nothing.

PRESETS
  starter    ~3.5 GB   essentials only
  standard   ~7 GB     adds Java, databases, an IDE
  full       ~9 GB     everything except local AI models
  ai         ~16 GB    standard plus local language models
  custom     nothing preselected except the required items

Re-running is always safe: installed items are detected and skipped, items
you unticked are remembered, and nothing is ever removed.

State:   $($Script:StateFile)
Profile: $($Script:ProfileFile)
"@ | Write-Host
}

# -- Main --------------------------------------------------------------------
# Sourced by the test harness? Then only the functions are wanted.
if ($env:DEVSETUP_SOURCE_ONLY -eq '1') { return }

# Read-only modes must not create a state directory, a state file or a log.
$Script:ReadOnly = [bool]($Help -or $Audit -or $Status -or $RevertPlan -or $DryRun -or
    $PSBoundParameters.ContainsKey('Project') -or $PSBoundParameters.ContainsKey('Export'))

# Interactive setup/phase/import with redirected stdin would otherwise accept
# Read-Host's EOF as the defaults and start installing.
$interactiveVerb = -not ($Help -or $Audit -or $Status -or $RevertPlan -or $Verify -or $Update -or $Reset -or
    $PSBoundParameters.ContainsKey('Project') -or $PSBoundParameters.ContainsKey('Export'))
if ([Console]::IsInputRedirected -and -not $Script:AssumeYes -and -not $env:DEVSETUP_NO_MENU -and $interactiveVerb) {
    Write-Host 'X   No terminal attached. Re-run from an interactive terminal, or add -Yes to run unattended.' -ForegroundColor Red
    exit 1
}

# Every non-read-only run gets a final log entry, even on a hard exit.
$Script:TrackRunEnd = -not ($Script:ReadOnly -or $Help -or $Reset)
if ($Script:TrackRunEnd) {
    try {
        $cancelHandler = [ConsoleCancelEventHandler]{
            param($sender, $eventArgs)
            $eventArgs.Cancel = $true
            if ($Script:TrackRunEnd -and -not $Script:RunLogged) {
                Write-RunLog 'interrupted (Ctrl+C)'
            }
            [Environment]::Exit(130)
        }
        [Console]::add_CancelKeyPress($cancelHandler)
    }
    catch { }
}

try {
Initialize-State
Load-Pins
Load-Extras
# The registry may know about tools installed after this shell started.
Update-SessionPath

# Install jq before the first catalog read. Help and Reset do not read the
# catalog, so they stay offline.
if (-not ($Help -or $Reset)) {
    [void](Ensure-Jq)
}

if ($Pin) {
    foreach ($entry in $Pin) {
        foreach ($tok in ($entry -split '[,\s]+' | Where-Object { $_ })) {
            if ($tok -notmatch '^([^=]+)=(.+)$') {
                Fail "--Pin needs cap=version (e.g. lang.python=3.12): $tok"
                exit 1
            }
            $cap = ConvertTo-CanonicalCapability $Matches[1]
            $ver = $Matches[2]
            if (-not (Test-PinValue $cap $ver)) { exit 1 }
            Set-CliPin $cap $ver
        }
    }
}
if ($Extra) {
    foreach ($entry in $Extra) {
        foreach ($tok in ($entry -split '[,\s]+' | Where-Object { $_ })) {
            if ($tok -notmatch '^([^=]+)=(.+)$') {
                Fail "--Extra needs cap=version (e.g. lang.python=3.12): $tok"
                exit 1
            }
            $cap = ConvertTo-CanonicalCapability $Matches[1]
            $ver = $Matches[2]
            if (-not (Test-PinValue $cap $ver)) { exit 1 }
            Set-ExtraCli $cap $ver
        }
    }
}

# Restore the preset from the last run.
if (-not $Preset -and $Script:State['PRESET']) {
    $Script:PresetName = $Script:State['PRESET']
}
Set-PresetLevel $Script:PresetName
if ($Preset -and -not $Script:DryRun -and -not $Script:ReadOnly) {
    $Script:State['PRESET'] = $Script:PresetName
    Save-State
}

if ($Help)    { Show-Help; exit 0 }

Load-CatalogData

if ($RevertPlan) {
    Invoke-RevertPlan
    exit 0
}

if ($Items) {
    if (-not (Test-ItemFilter $Items)) { exit 1 }
    $Script:ItemFilter = @($Items -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { ConvertTo-CanonicalCapability $_ })
    $Script:ItemFilterGiven = $true
}
if ($Audit)   { Invoke-Audit; exit 0 }
if ($SelfUpdate) {
    if (-not (Invoke-SelfUpdate)) {
        Write-RunLog 'self-update failed'
        exit 1
    }
    Write-RunLog 'self-update complete'
    exit 0
}
if ($Add) {
    if (-not (Invoke-Add $Add $Source $Type $Package)) { exit 1 }
    Write-RunLog 'add complete'
    exit 0
}
if ($Update)  {
    $updateFailed = Invoke-UpdateMode
    if ($updateFailed -gt 0) {
        Write-RunLog 'update finished with failures'
        exit 1
    }
    Write-RunLog 'update complete'
    exit 0
}
if ($Status)  { $Script:NoWrite = $true; Show-Status; exit 0 }
if ($Verify)  { Invoke-Verify; Show-Status; Write-RunLog 'verify complete'; exit 0 }
if ($Reset)   { Invoke-Reset; exit 0 }
if ($PSBoundParameters.ContainsKey('Project')) {
    $m = Invoke-ProjectCheck $(if ($Project) { $Project } else { '.' })
    if ($m -gt 0) { exit 4 } else { exit 0 }
}
if ($PSBoundParameters.ContainsKey('Export')) {
    Invoke-Export $(if ($Export) { $Export } else { $Script:ProfileFile }) | Out-Null
    exit 0
}
if ($PSBoundParameters.ContainsKey('Phase')) {
    if ($Phase -lt 0 -or $Phase -gt 11) {
        Fail 'Phase must be a number from 0 to 11.'
        exit 1
    }
    if ($Phase -eq 0) {
        if ($Script:DryRun -or (Get-PhaseStatus 0) -ne 'DONE') { Invoke-Preflight }
        Show-Status
        Write-RunLog 'phase 0 complete'
        exit 0
    }
    if ((Get-PhaseStatus 0) -ne 'DONE' -and -not $Script:DryRun) { Invoke-Preflight }
    Invoke-Phase $Phase
    Show-Status
    if ($Script:Failures.Count -gt 0) {
        Write-RunLog "phase $Phase finished with failures"
        exit 1
    }
    Write-RunLog "phase $Phase complete"
    exit 0
}
if ($Import) {
    if (-not (Invoke-ImportProfile $Import)) { exit 1 }
    Invoke-Setup $false
    if ((Get-SetupExitCode) -ne 0) { exit 1 }
    exit 0
}

Write-Host ''
if ($Script:DryRun) {
    Write-Host '  Log:   (dry run - no log written)'
    Write-Host '  State: (dry run - progress not saved)'
}
else {
    Write-Host "  Log:   $($Script:LogFile)"
    Write-Host "  State: $($Script:StateFile)"
}
if ($Script:DryRun) { Write-Host '  DRY RUN - nothing will be installed or changed.' -ForegroundColor Yellow }

if ($Script:AssumeYes -or $env:DEVSETUP_NO_MENU) {
    Invoke-Setup $false
}
else {
    Show-Menu
}

exit (Get-SetupExitCode)
}
finally {
    if ($Script:TrackRunEnd -and -not $Script:RunLogged) {
        Write-RunLog 'failed'
    }
}
