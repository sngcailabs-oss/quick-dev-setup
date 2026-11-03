# =============================================================================
#  devsetup.ps1  -  one interactive setup for a Windows developer machine
#  Windows 10 / 11 - PowerShell 5.1+                                    v1.0.0
#
#  This is the Windows twin of devsetup.sh. Same screens, same phase numbers,
#  same capability keys, same state format, same profile file. Only the
#  package backend differs: winget here, Homebrew / apt elsewhere.
#
#  DESIGN CONTRACT - identical to devsetup.sh:
#   1. One catalog describes WHAT. One map describes HOW, for Windows.
#   2. Every item is a capability key (lang.node22), never a package name.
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
    [switch]$Verify,
    [switch]$Reset,
    [switch]$DryRun,
    [switch]$Yes,
    [int]$Phase = 0,
    [string]$Project,
    [string]$Export,
    [string]$Import,
    [switch]$Help
)

$ErrorActionPreference = 'Continue'
$Script:Version = '1.0.0'
$Script:Prog = 'devsetup.ps1'

$Script:DryRun  = [bool]$DryRun
$Script:AssumeYes = [bool]$Yes
$Script:PresetName = if ($Preset) { $Preset } else { 'standard' }
$Script:PresetLevel = 2
$Script:Failures = @()
$Script:Cat = @()
$Script:Overrides = @{}
$Script:NoWrite = $false
$Script:Sel = @()
$Script:Inst = @()

# -- Output helpers ----------------------------------------------------------
function Info    { param($m) Write-Host "i   $m" -ForegroundColor Cyan }
function Success { param($m) Write-Host "OK  $m" -ForegroundColor Green }
function Warn    { param($m) Write-Host "!   $m" -ForegroundColor Yellow }
function Fail    { param($m) Write-Host "X   $m" -ForegroundColor Red }
function Step    { param($m) Write-Host "    $m" -ForegroundColor DarkGray }
function Rule    { Write-Host ('-' * 68) -ForegroundColor DarkCyan }
function Header  { param($m) Write-Host ''; Rule; Write-Host "  $m" -ForegroundColor Cyan; Rule }

# -- State -------------------------------------------------------------------
$Script:StateDir = if ($env:DEVSETUP_STATE_DIR) { $env:DEVSETUP_STATE_DIR } else { Join-Path $env:LOCALAPPDATA 'devsetup' }
$Script:StateFile = Join-Path $Script:StateDir 'state'
$Script:ProfileFile = Join-Path $Script:StateDir 'profile.tsv'
$Script:LogFile = Join-Path $Script:StateDir ("setup-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$Script:State = @{}

function Initialize-State {
    if (-not (Test-Path $Script:StateDir)) { New-Item -ItemType Directory -Path $Script:StateDir -Force | Out-Null }
    if (-not (Test-Path $Script:StateFile)) { New-Item -ItemType File -Path $Script:StateFile -Force | Out-Null }
    $Script:State = @{}
    foreach ($line in (Get-Content $Script:StateFile -ErrorAction SilentlyContinue)) {
        if ($line -match '^([^=]+)=(.*)$') { $Script:State[$Matches[1]] = $Matches[2] }
    }
    if (-not (Test-Path $Script:LogFile)) { New-Item -ItemType File -Path $Script:LogFile -Force | Out-Null }
}

function Save-State {
    $out = @()
    foreach ($k in $Script:State.Keys) { $out += "$k=$($Script:State[$k])" }
    Set-Content -Path $Script:StateFile -Value $out -Encoding UTF8
}

function Log-Line {
    param($m)
    Add-Content -Path $Script:LogFile -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m)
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
    if ($Script:DryRun) { return }
    $Script:State["SKIP_PHASE_$p"] = $skips
    Save-State
}

# -- Catalog -----------------------------------------------------------------
function Add-Item {
    param($Capability, $Name, $SizeMB, $Description, $Tier, $Check)
    $Script:Cat += [pscustomobject]@{
        Capability  = $Capability
        Name        = $Name
        SizeMB      = [int]$SizeMB
        Description = $Description
        Tier        = "$Tier"
        Check       = $Check
    }
}

function Get-PhaseTitle {
    param($p)
    switch ($p) {
        0  { 'Ready to install' }
        1  { 'Comfortable terminal' }
        2  { 'Git and GitHub' }
        3  { 'Languages' }
        4  { 'Node.js and AI agents' }
        5  { 'Containers, Kubernetes and cloud' }
        6  { 'Databases and local HTTPS' }
        7  { 'Editors and apps' }
        8  { 'Local AI models' }
        9  { 'Workspace and shell profile' }
        10 { 'Finishing touches' }
    }
}

function Get-PhaseOutcome {
    param($p)
    switch ($p) {
        0  { 'Everything below can actually install.' }
        1  { 'Move around and search the shell without fighting it.' }
        2  { 'Clone a repo, commit as yourself, push to GitHub with no password.' }
        3  { 'Run Python, Node, Java and Go projects.' }
        4  { 'Use AI coding agents and the Node package ecosystem.' }
        5  { 'docker compose up, and talk to Azure, AWS and Kubernetes.' }
        6  { 'A real Postgres client and trusted HTTPS on localhost.' }
        7  { 'An IDE, a browser and a terminal that stay out of your way.' }
        8  { 'Run a language model offline, no API key, no bill.' }
        9  { 'A tidy workspace and a PowerShell profile you can read.' }
        10 { 'Trust local certs, snapshot the machine, clean up.' }
    }
}

function Get-Catalog {
    param($p)
    $Script:Cat = @()
    switch ($p) {
        1 {
            Add-Item 'shell.starship'            'Starship'          10   'fast shell prompt with git status'          1   'cmd:starship'
            Add-Item 'shell.fzf'                 'fzf'               3    'Ctrl-R fuzzy history, fuzzy file picker'    1   'cmd:fzf'
            Add-Item 'shell.eza'                 'eza'               3    'ls with icons and colours'                  1   'cmd:eza'
            Add-Item 'shell.bat'                 'bat'               5    'cat with syntax highlighting'               1   'cmd:bat'
            Add-Item 'shell.ripgrep'             'ripgrep'           3    'fast text search with rg'                   1   'cmd:rg'
            Add-Item 'shell.fd'                  'fd'                2    'fast, friendly file finder'                 1   'cmd:fd'
            Add-Item 'shell.tree'                'tree'              1    'show a folder as a tree'                    1   'cmd:tree'
            Add-Item 'shell.jq'                  'jq'                2    'read and format JSON'                       1   'cmd:jq'
            Add-Item 'shell.htop'                'htop'              1    'interactive process viewer'                 1   'na'
            Add-Item 'shell.tldr'                'tldr'              5    'example-first man pages'                    1   'cmd:tldr'
            Add-Item 'shell.tmux'                'tmux'              1    'sessions that survive a disconnect'         1   'na'
            Add-Item 'shell.zoxide'              'zoxide'            1    'z jumps to folders you use often'           1   'cmd:zoxide'
            Add-Item 'shell.wget'                'wget'              5    'curl.exe already ships with Windows'        1   'na'
            Add-Item 'shell.yq'                  'yq'                12   'read and format YAML'                       2   'cmd:yq'
            Add-Item 'shell.direnv'              'direnv'            3    'per-folder environment loading'             2   'cmd:direnv'
            Add-Item 'shell.zsh-autosuggestions' 'zsh-autosuggestions' 1  'not applicable, PowerShell predicts'        1   'na'
            Add-Item 'shell.zsh-syntax-highlighting' 'zsh-syntax-highlighting' 1 'not applicable on Windows'             1   'na'
            Add-Item 'shell.zsh-completions'     'zsh-completions'   2    'not applicable on Windows'                  2   'na'
        }
        2 {
            Add-Item 'git.core'          'Git'              40   'Git for Windows, with OpenSSH'             'req' 'cmd:git'
            Add-Item 'git.identity'      'Git identity'     0    'set your name and email once'              'req' 'gitcfg:user.email'
            Add-Item 'git.sshkey'        'SSH key'          0    'Ed25519 key so GitHub stops asking for a password' 'req' 'file:~/.ssh/id_ed25519'
            Add-Item 'git.gh'            'GitHub CLI'       30   'login, open PRs, read issues from the terminal' 1 'cmd:gh'
            Add-Item 'git.delta'         'delta'            5    'side-by-side diffs you can actually read'   1    'cmd:delta'
            Add-Item 'git.lfs'           'Git LFS'          5    'keep big binaries out of history'           2    'cmd:git-lfs'
            Add-Item 'git.precommit'     'pre-commit'       10   'run linters before every commit'            2    'cmd:pre-commit'
            Add-Item 'git.gnupg'         'GnuPG'            10   'sign commits, encrypt secrets'              3    'cmd:gpg'
        }
        3 {
            Add-Item 'lang.uv'           'uv'               15   'fast Python installs and venvs'             'req' 'cmd:uv'
            Add-Item 'lang.python312'    'Python 3.12'      60   'managed by uv, nothing to compile'          'req' 'py:3.12'
            Add-Item 'lang.fnm'          'fnm'              5    'fast Node version manager'                  'req' 'cmd:fnm'
            Add-Item 'lang.node22'       'Node.js 22 LTS'   70   'current LTS runtime'                        'req' 'node:22'
            Add-Item 'lang.java21'       'OpenJDK 21'       300  'current Java LTS'                           2    'java21'
            Add-Item 'lang.jenv'         'jenv'             1    'not needed: JAVA_HOME does this on Windows' 2    'na'
            Add-Item 'lang.go'           'Go'               200  'Go toolchain'                               2    'cmd:go'
            Add-Item 'lang.bun'          'Bun'              40   'fast JS runtime and package manager'        2    'cmd:bun'
            Add-Item 'lang.pyenv'        'pyenv-win'        600  'compile older Pythons when a repo needs one' 3   'cmd:pyenv'
            Add-Item 'lang.rust'         'Rust'             700  'rustup toolchain'                           3    'cmd:cargo'
        }
        4 {
            Add-Item 'js.pnpm'           'pnpm'             10   'disk-efficient node packages'               1   'cmd:pnpm'
            Add-Item 'js.typescript'     'TypeScript'       10   'tsc compiler'                               1   'cmd:tsc'
            Add-Item 'js.tsnode'         'ts-node'          5    'run TypeScript without a build step'         2   'cmd:ts-node'
            Add-Item 'ai.claude'         'Claude Code'      30   'Anthropic terminal coding agent'             2   'cmd:claude'
            Add-Item 'ai.codex'          'Codex CLI'        30   'OpenAI terminal coding agent'                2   'cmd:codex'
            Add-Item 'ai.opencode'       'OpenCode'         40   'open-source agent, works with any model provider' 2 'cmd:opencode'
            Add-Item 'ai.jcode'          'jcode'            30   'Rust agent harness for multi-agent workflows' 2  'cmd:jcode'
            Add-Item 'ai.copilot'        'Copilot CLI'      20   'GitHub Copilot in the terminal'              3   'cmd:copilot'
        }
        5 {
            Add-Item 'ops.orbstack'      'OrbStack'         250  'macOS only, use Docker Desktop or WSL2'      1   'na'
            Add-Item 'ops.docker'        'Docker Desktop'   1200 'containers plus the WSL2 backend'            1   'cmd:docker'
            Add-Item 'ops.kubectl'       'kubectl'          60   'talk to Kubernetes clusters'                 2   'cmd:kubectl'
            Add-Item 'ops.helm'          'Helm'             20   'Kubernetes package manager'                  2   'cmd:helm'
            Add-Item 'ops.lazydocker'    'lazydocker'       15   'terminal UI for containers'                  2   'cmd:lazydocker'
            Add-Item 'ops.awscli'        'AWS CLI'          60   'AWS from the terminal'                       2   'cmd:aws'
            Add-Item 'ops.k9s'           'k9s'              40   'terminal UI for Kubernetes'                  3   'cmd:k9s'
            Add-Item 'ops.terraform'     'Terraform'        90   'infrastructure as code'                      3   'cmd:terraform'
            Add-Item 'ops.flyctl'        'flyctl'           40   'deploy to Fly.io'                            3   'cmd:flyctl'
            Add-Item 'ops.gcloud'        'Google Cloud SDK' 500  'gcloud and gsutil'                           3   'cmd:gcloud'
            Add-Item 'ops.azure'         'Azure CLI'        400  'az from the terminal'                        3   'cmd:az'
        }
        6 {
            Add-Item 'data.libpq'        'PostgreSQL'       400  'psql client and server'                      2   'cmd:psql'
            Add-Item 'data.rediscli'     'redis-cli'        10   'use the Redis container in the data stack'   2   'na'
            Add-Item 'data.pgcli'        'pgcli'            15   'psql with autocomplete'                      2   'cmd:pgcli'
            Add-Item 'data.mkcert'       'mkcert'           5    'trusted HTTPS on localhost'                  2   'cmd:mkcert'
            Add-Item 'data.nss'          'NSS tools'        3    'bundled with Windows already'                2   'na'
            Add-Item 'data.tableplus'    'TablePlus'        150  'database GUI'                                2   'cmd:tableplus'
        }
        7 {
            Add-Item 'app.chrome'        'Google Chrome'          250  'the browser everything is tested in'    1   'file:C:\Program Files\Google\Chrome\Application\chrome.exe'
            Add-Item 'app.vscode'        'VS Code'                350  'editor with the extensions you need'    1   'cmd:code'
            Add-Item 'app.warp'          'Warp'                   150  'macOS only, Windows Terminal ships built in' 1 'na'
            Add-Item 'app.raycast'       'Raycast'                100  'macOS only, PowerToys Run is the equivalent' 1 'na'
            Add-Item 'app.intellij'      'IntelliJ IDEA CE'       1200 'Java and Kotlin IDE'                    2   'cmd:idea'
            Add-Item 'app.iterm2'        'iTerm2'                 50   'macOS only'                             2   'na'
            Add-Item 'app.obsidian'      'Obsidian'               200  'markdown notes for architecture docs'   3   'cmd:obsidian'
            Add-Item 'app.postman'       'Postman'                250  'API testing GUI'                        3   'cmd:postman'
            Add-Item 'app.stats'         'Stats'                  15   'macOS only'                             3   'na'
            Add-Item 'app.rectangle'     'Rectangle'              15   'macOS only, PowerToys FancyZones is the equivalent' 3 'na'
            Add-Item 'app.alt-tab'       'AltTab'                 10   'macOS only, Alt-Tab is built in on Windows' 3 'na'
            Add-Item 'app.dbeaver'       'DBeaver CE'             400  'universal database GUI'                 3   'file:C:\Program Files\DBeaver\dbeaver.exe'
            Add-Item 'app.ulauncher'     'Ulauncher'              20   'Linux only, PowerToys Run is the equivalent' 3 'na'
            Add-Item 'macos.mas'         'mas'                    5    'macOS only'                             3   'na'
            Add-Item 'macos.swiftlint'   'SwiftLint'              20   'macOS only'                             3   'na'
            Add-Item 'macos.xcbeautify'  'xcbeautify'             5    'macOS only'                             3   'na'
        }
        8 {
            Add-Item 'llm.ollama'        'Ollama'            500  'run LLMs locally'                           4   'cmd:ollama'
            Add-Item 'llm.qwen'          'Qwen2.5 Coder 7B'  4700 'best small coding model'                    4   'model:qwen2.5-coder'
            Add-Item 'llm.llama'         'Llama 3.2 3B'      2000 'general purpose small model'                4   'model:llama3.2'
            Add-Item 'llm.nomic'         'nomic-embed-text'  274  'embeddings for RAG'                         4   'model:nomic-embed-text'
        }
        9 {
            Add-Item 'ws.dirs'           'Workspace folders' 0    'a dev folder with one folder per kind of work' 'req' 'file:~/dev/data-stack'
            Add-Item 'ws.datastack'      'Local data stack'  0    'Postgres, MySQL, MariaDB, Redis, Chroma'     2    'file:~/dev/data-stack/docker-compose.yml'
            Add-Item 'ws.shellprofile'   'PowerShell profile' 0   'PATH and aliases, inside a marked block'     'req' 'file:~/.devsetup/profile-applied'
            Add-Item 'ws.brewfile'       'winget snapshot'   0    'rebuild this machine from one file'          3    'file:~/dev/winget-apps.json'
        }
        10 {
            Add-Item 'fin.mkcertca'      'Trust the local CA' 0   'browsers stop warning on localhost'          2    'never'
            Add-Item 'fin.defaults'      'Windows tweaks'     0   'not applied automatically on Windows'        3    'na'
            Add-Item 'fin.cleanup'       'Cleanup'            0   'clear temp files and old installers'         1    'never'
        }
    }
    return $Script:Cat
}

# -- Windows package map: capability -> @(type, package) ---------------------
$Script:WinMap = @{
    'shell.starship'            = @('winget','Starship.Starship')
    'shell.fzf'                 = @('winget','junegunn.fzf')
    'shell.eza'                 = @('winget','eza-community.eza')
    'shell.bat'                 = @('winget','sharkdp.bat')
    'shell.ripgrep'             = @('winget','BurntSushi.ripgrep.MSVC')
    'shell.fd'                  = @('winget','sharkdp.fd')
    'shell.tree'                = @('winget','tree')
    'shell.jq'                  = @('winget','jqlang.jq')
    'shell.tldr'                = @('winget','tldr-pages.tlrc')
    'shell.zoxide'              = @('winget','ajeetdsouza.zoxide')
    'shell.yq'                  = @('winget','MikeFarah.yq')
    'shell.direnv'              = @('winget','direnv.direnv')
    'git.core'                  = @('winget','Git.Git')
    'git.identity'              = @('action','git.identity')
    'git.sshkey'                = @('action','git.sshkey')
    'git.gh'                    = @('winget','GitHub.cli')
    'git.delta'                 = @('winget','dandavison.delta')
    'git.lfs'                   = @('winget','GitHub.GitLFS')
    'git.precommit'             = @('uv-tool','pre-commit')
    'git.gnupg'                 = @('winget','GnuPG.GnuPG')
    'lang.uv'                   = @('winget','astral-sh.uv')
    'lang.python312'            = @('uv-py','3.12')
    'lang.fnm'                  = @('winget','Schniz.fnm')
    'lang.node22'               = @('fnm-node','22')
    'lang.java21'               = @('winget','EclipseAdoptium.Temurin.21.JDK')
    'lang.go'                   = @('winget','GoLang.Go')
    'lang.bun'                  = @('winget','Oven-sh.Bun')
    'lang.pyenv'                = @('winget','pyenv-win.pyenv-win')
    'lang.rust'                 = @('winget','Rustlang.Rustup')
    'js.pnpm'                   = @('winget','pnpm.pnpm')
    'js.typescript'             = @('npm-g','typescript')
    'js.tsnode'                 = @('npm-g','ts-node')
    'ai.claude'                 = @('npm-g','@anthropic-ai/claude-code')
    'ai.codex'                  = @('npm-g','@openai/codex')
    'ai.opencode'               = @('npm-g','opencode-ai')
    'ai.jcode'                  = @('manual','Install jcode from https://github.com/1jehuang/jcode')
    'ai.copilot'                = @('npm-g','@github/copilot')
    'ops.docker'                = @('winget','Docker.DockerDesktop')
    'ops.kubectl'               = @('winget','Kubernetes.kubectl')
    'ops.helm'                  = @('winget','Helm.Helm')
    'ops.lazydocker'            = @('winget','jesseduffield.lazydocker')
    'ops.awscli'                = @('winget','Amazon.AWSCLI')
    'ops.k9s'                   = @('winget','derailed.k9s')
    'ops.terraform'             = @('winget','Hashicorp.Terraform')
    'ops.flyctl'                = @('winget','fly-io.flyctl')
    'ops.gcloud'                = @('winget','Google.CloudSDK')
    'ops.azure'                 = @('winget','Microsoft.AzureCLI')
    'data.libpq'                = @('winget','PostgreSQL.PostgreSQL.16')
    'data.pgcli'                = @('uv-tool','pgcli')
    'data.mkcert'               = @('winget','FiloSottile.mkcert')
    'data.tableplus'            = @('winget','TablePlus.TablePlus')
    'app.dbeaver'               = @('winget','dbeaver.dbeaver')
    'app.chrome'                = @('winget','Google.Chrome')
    'app.vscode'                = @('winget','Microsoft.VisualStudioCode')
    'app.intellij'              = @('winget','JetBrains.IntelliJIDEA.Community')
    'app.obsidian'              = @('winget','Obsidian.Obsidian')
    'app.postman'               = @('winget','Postman.Postman')
    'llm.ollama'                = @('winget','Ollama.Ollama')
    'llm.qwen'                  = @('ollama-model','qwen2.5-coder:7b')
    'llm.llama'                 = @('ollama-model','llama3.2')
    'llm.nomic'                 = @('ollama-model','nomic-embed-text')
    'ws.dirs'                   = @('action','ws.dirs')
    'ws.datastack'              = @('action','ws.datastack')
    'ws.shellprofile'           = @('action','ws.shellprofile')
    'ws.brewfile'               = @('action','ws.brewfile')
    'fin.mkcertca'              = @('action','fin.mkcertca')
    'fin.cleanup'               = @('action','fin.cleanup')
}

function Resolve-Capability {
    param($cap)
    if ($Script:WinMap.ContainsKey($cap)) { return $Script:WinMap[$cap] }
    return @('na','')
}

# -- Checks ------------------------------------------------------------------
function Expand-Path {
    param($p)
    return $p.Replace('~', $env:USERPROFILE)
}

function Get-JavaMajor {
    $exe = Get-Command java -ErrorAction SilentlyContinue
    if (-not $exe) { return '' }
    $out = & java -version 2>&1 | Select-Object -First 1
    if ("$out" -match 'version "(\d+)') { return $Matches[1] }
    return ''
}

function Test-Check {
    param($Check, $Type, $Pkg)
    $kind = $Check
    $arg = ''
    if ($Check -like '*:*') {
        $kind = $Check.Substring(0, $Check.IndexOf(':'))
        $arg = $Check.Substring($Check.IndexOf(':') + 1)
    }
    switch ($kind) {
        'na'     { return $false }
        'never'  { return $false }
        'cmd'    { return [bool](Get-Command $arg -ErrorAction SilentlyContinue) }
        'app'    { return (Test-Path $arg) }
        'file'   { return (Test-Path (Expand-Path $arg)) }
        'marker' {
            $f = Expand-Path $arg
            if (-not (Test-Path $f)) { return $false }
            return [bool](Select-String -Path $f -Pattern '>>> devsetup >>>' -Quiet -ErrorAction SilentlyContinue)
        }
        'node'   {
            if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { return $false }
            $list = & fnm list 2>$null
            return [bool]($list | Select-String -Pattern "v$arg" -Quiet)
        }
        'py'     {
            if (-not (Get-Command uv -ErrorAction SilentlyContinue)) { return $false }
            $list = & uv python list 2>$null
            return [bool]($list | Select-String -Pattern ([regex]::Escape($arg)) -Quiet)
        }
        'model'  {
            if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) { return $false }
            $list = & ollama list 2>$null
            return [bool]($list | Select-String -Pattern ([regex]::Escape($arg)) -Quiet)
        }
        'gitcfg' {
            $v = & git config --global $arg 2>$null
            return [bool]$v
        }
        'java21' { return ((Get-JavaMajor) -eq '21') }
        default  { return $false }
    }
}

function Test-TierIncluded {
    param($tier)
    if ($tier -eq 'req') { return $true }
    return ([int]$Script:PresetLevel -ge [int]$tier)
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
    if ($code -eq 0 -or $code -eq -1978335189) { Success "$Name installed"; return $true }
    Fail "winget could not install $Name (exit $code)"
    return $false
}

function Install-NpmGlobal {
    param($Pkg, $Name)
    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
        Warn 'npm is not on PATH, install Node.js first (Phase 3)'
        return $false
    }
    if ($Script:DryRun) { Info "[dry-run] npm install -g $Pkg"; return $true }
    Info "Installing $Name..."
    & npm install -g $Pkg | Out-Null
    if ($LASTEXITCODE -eq 0) { Success "$Name installed"; return $true }
    Fail "npm could not install $Name"
    return $false
}

function Install-UvTool {
    param($Pkg, $Name)
    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
        Warn 'uv is not on PATH, install uv first (Phase 3)'
        return $false
    }
    if ($Script:DryRun) { Info "[dry-run] uv tool install $Pkg"; return $true }
    Info "Installing $Name..."
    & uv tool install $Pkg | Out-Null
    if ($LASTEXITCODE -eq 0) { Success "$Name installed"; return $true }
    Fail "uv could not install $Name"
    return $false
}

function Install-UvPython {
    param($Ver)
    if ((Get-Command uv -ErrorAction SilentlyContinue) -and ((& uv python list 2>$null) | Select-String -Pattern $Ver -Quiet)) {
        Info "Python $Ver already available"
        return $true
    }
    if ($Script:DryRun) { Info "[dry-run] uv python install $Ver"; return $true }
    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) { Warn 'uv missing'; return $false }
    Info "Installing Python $Ver via uv (no compiling)..."
    & uv python install $Ver | Out-Null
    if ($LASTEXITCODE -eq 0) { Success "Python $Ver installed"; return $true }
    Fail "uv could not install Python $Ver"
    return $false
}

function Install-FnmNode {
    param($Ver)
    if ((Get-Command fnm -ErrorAction SilentlyContinue) -and ((& fnm list 2>$null) | Select-String -Pattern "v$Ver" -Quiet)) {
        Info "Node.js $Ver already installed"
        return $true
    }
    if ($Script:DryRun) { Info "[dry-run] fnm install $Ver"; return $true }
    if (-not (Get-Command fnm -ErrorAction SilentlyContinue)) { Warn 'fnm missing'; return $false }
    Info "Installing Node.js $Ver..."
    & fnm install $Ver | Out-Null
    if ($LASTEXITCODE -eq 0) { & fnm default $Ver | Out-Null; Success "Node.js $Ver installed"; return $true }
    Fail "fnm could not install Node.js $Ver"
    return $false
}

function Install-OllamaModel {
    param($Model)
    if ((Get-Command ollama -ErrorAction SilentlyContinue) -and ((& ollama list 2>$null) | Select-String -Pattern $Model -Quiet)) {
        Info "$Model already pulled"
        return $true
    }
    if ($Script:DryRun) { Info "[dry-run] ollama pull $Model"; return $true }
    if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) { Warn 'ollama missing'; return $false }
    Info "Pulling $Model (this is the slow one)..."
    & ollama pull $Model
    if ($LASTEXITCODE -eq 0) { Success "$Model pulled"; return $true }
    Fail "could not pull $Model"
    return $false
}

# -- Actions -----------------------------------------------------------------
function Invoke-GitIdentity {
    $name = & git config --global user.name 2>$null
    $email = & git config --global user.email 2>$null
    if ($name -and $email) { Info "Git identity already set ($name <$email>)"; return $true }
    if ($Script:DryRun) { Info '[dry-run] git config --global user.name / user.email'; return $true }
    Info 'Git needs a name and email on every commit.'
    if (-not $Script:AssumeYes) {
        $n = Read-Host '    Your name'
        if ($n) { & git config --global user.name $n }
        $e = Read-Host '    Your email'
        if ($e) { & git config --global user.email $e }
    }
    Success 'Git identity configured'
    return $true
}

function Invoke-SshKey {
    $key = Join-Path $env:USERPROFILE '.ssh\id_ed25519'
    if (Test-Path $key) { Info 'SSH key already exists'; return $true }
    if ($Script:DryRun) { Info '[dry-run] ssh-keygen -t ed25519'; return $true }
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
    image: postgres:16-alpine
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
    image: mysql:8.0
    container_name: dev_mysql
    restart: unless-stopped
    ports: ["127.0.0.1:3306:3306"]
    environment:
      MYSQL_ROOT_PASSWORD: root_password
      MYSQL_DATABASE: dev_db
    volumes: [mysql_data:/var/lib/mysql]
  mariadb:
    image: mariadb:11
    container_name: dev_mariadb
    restart: unless-stopped
    ports: ["127.0.0.1:3307:3306"]
    environment:
      MARIADB_ROOT_PASSWORD: root_password
      MARIADB_DATABASE: maria_db
    volumes: [mariadb_data:/var/lib/mysql]
  redis:
    image: redis:7-alpine
    container_name: dev_redis
    restart: unless-stopped
    ports: ["127.0.0.1:6379:6379"]
    volumes: [redis_data:/data]
  chroma:
    image: chromadb/chroma:latest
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
    Set-Content -Path $file -Value $compose -Encoding UTF8
    Success "Data stack written to $file"
    Step 'Start it with: cd ~/dev/data-stack; docker compose up -d'
    return $true
}

function Set-ManagedBlock {
    param($File, $Body)
    if ($Script:DryRun) { Info "[dry-run] update managed block in $File"; return $true }
    $lines = @()
    if (Test-Path $File) {
        Copy-Item $File "$File.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
        $skip = $false
        foreach ($l in (Get-Content $File)) {
            if ($l -match '^# >>> devsetup >>>') { $skip = $true; continue }
            if ($l -match '^# <<< devsetup <<<') { $skip = $false; continue }
            if (-not $skip) { $lines += $l }
        }
    }
    $lines += ''
    $lines += '# >>> devsetup >>> managed by devsetup.ps1, edits below are overwritten'
    $lines += $Body
    $lines += '# <<< devsetup <<<'
    Set-Content -Path $File -Value $lines -Encoding UTF8
    return $true
}

function Invoke-ShellProfile {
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
    Invoke-Expression (& { (direnv hook pwsh | Out-String) })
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
    $dir = Split-Path $profilePath -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (-not (Test-Path $profilePath)) { New-Item -ItemType File -Path $profilePath -Force | Out-Null }
    Set-ManagedBlock -File $profilePath -Body $body | Out-Null
    if (-not $Script:DryRun) {
        $mark = Join-Path $env:USERPROFILE '.devsetup\profile-applied'
        New-Item -ItemType Directory -Path (Split-Path $mark) -Force | Out-Null
        Set-Content -Path $mark -Value (Get-Date -Format o) -Encoding UTF8
    }
    Success 'PowerShell profile updated (backup kept alongside the original)'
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
    if (-not (Get-Command mkcert -ErrorAction SilentlyContinue)) { Warn 'mkcert not installed'; return $false }
    if ($Script:DryRun) { Info '[dry-run] mkcert -install'; return $true }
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
    Warn "$Name has no unattended installer on Windows."
    Step $Instruction
    if ($Script:AssumeYes) {
        Warn "$Name skipped, install it manually then re-run."
        return $false
    }
    $a = Read-Host '    Press Enter once installed, or type skip'
    if ($a -eq 'skip') { Info "$Name skipped by you"; return $false }
    Success "$Name marked as installed by you"
    return $true
}

function Install-Capability {
    param($cap, $name)
    $r = Resolve-Capability $cap
    $type = $r[0]
    $pkg = $r[1]
    switch ($type) {
        'na'            { Info "$name is not available on Windows, skipped"; return $true }
        'winget'        { return (Install-Winget $pkg $name) }
        'npm-g'         { return (Install-NpmGlobal $pkg $name) }
        'uv-tool'       { return (Install-UvTool $pkg $name) }
        'uv-py'         { return (Install-UvPython $pkg) }
        'fnm-node'      { return (Install-FnmNode $pkg) }
        'ollama-model'  { return (Install-OllamaModel $pkg) }
        'manual'        { return (Install-Manual $name $pkg) }
        'action'        { return (Invoke-Action $pkg) }
        default         { Warn "no installer for type '$type'"; return $false }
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

function Build-UpdateList {
    $list = New-Object System.Collections.ArrayList
    for ($p = 1; $p -le 10; $p++) {
        Get-Catalog $p | Out-Null
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na') { continue }
            if (-not (Test-UpdateCapable $r[0])) { continue }
            if (-not (Test-Check $it.Check $r[0] $r[1])) { continue }
            [void]$list.Add([pscustomobject]@{
                Capability = $it.Capability
                Name       = $it.Name
                Type       = $r[0]
                Pkg        = $r[1]
                Selected   = $false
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
        Write-Host ('  {0,2} {1} {2,-28} installed' -f ($i + 1), $box, $items[$i].Name) -ForegroundColor $colour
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
            if ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq -1978335189) { Success "$($item.Name) updated"; return $true }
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
            & uv python upgrade $item.Pkg | Out-Null
            if ($LASTEXITCODE -eq 0) { Success "Python $($item.Pkg) updated"; return $true }
            Fail "could not update Python $($item.Pkg)"; return $false
        }
        'fnm-node' {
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

function Invoke-UpdateMode {
    Info 'Checking what is installed...'
    $items = Build-UpdateList
    if ($items.Count -eq 0) {
        Warn 'Nothing on this machine can be updated by this script yet.'
        return
    }

    while ($true) {
        Show-UpdateList $items
        $answer = Read-Host '  >'
        $a = "$answer".Trim().ToLower()
        if ($a -eq '') { break }
        elseif ($a -eq 'all' -or $a -eq 'a') { foreach ($it in $items) { $it.Selected = $true } }
        elseif ($a -eq 'none' -or $a -eq 'n') { foreach ($it in $items) { $it.Selected = $false } }
        elseif ($a -eq '?') { Write-Host '  Type numbers to select, -3 to remove, all, none, enter to continue.' }
        elseif ($a -eq 'q') { Info 'Nothing was updated.'; return }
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
    if ($chosen.Count -eq 0) { Info 'Nothing selected, so nothing was updated.'; return }

    if (-not $Script:AssumeYes) {
        $go = Read-Host ("  Update {0} tool(s)? [Y/n]" -f $chosen.Count)
        if ($go -and $go -notmatch '^[Yy]') { Info 'Cancelled.'; return }
    }

    $failed = 0
    $i = 0
    foreach ($it in $items) {
        if (-not $it.Selected) { continue }
        $i++
        Write-Host ''
        Write-Host "  ($i/$($chosen.Count)) $($it.Name)" -ForegroundColor White
        if (-not (Update-Capability $it)) { $failed++ }
    }

    Write-Host ''
    if ($failed -eq 0) { Success "All $($chosen.Count) selected tool(s) updated." }
    else { Warn "$failed of $($chosen.Count) could not be updated." }
    Write-Host ''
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
        Write-Host '  skip = skip this phase   -   ? = help   -   q = save and quit' -ForegroundColor DarkGray
    }
    Write-Host ''
}

function Show-Phase {
    param($p)
    Write-Host ''
    Rule
    Write-Host "  Phase $p of 10 - $(Get-PhaseTitle $p)" -ForegroundColor Cyan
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

        Write-Host ('  {0,2} {1} {2,-28} {3,-9} {4,8}  {5}{6}' -f $idx, $box, $it.Name, $tierLabel, $size, $it.Description, $suffix) -ForegroundColor $colour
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
        if ($Script:Inst[$i] -eq 0) { $Script:Sel[$i] = $want }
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
        elseif (Test-Check $it.Check $type $pkg) {
            $Script:Inst += 1
            $Script:Sel += 0
            $Script:DefaultSel += 0
        }
        else {
            $Script:Inst += 0
            if ($Script:Overrides.ContainsKey($it.Capability)) { $Script:Sel += $Script:Overrides[$it.Capability] }
            elseif (Test-Skipped $p $it.Capability) { $Script:Sel += 0 }
            elseif (Test-TierIncluded $it.Tier) { $Script:Sel += 1 }
            else { $Script:Sel += 0 }
            $Script:DefaultSel += $Script:Sel[$i]
        }
    }

    $count = 0
    $total = 0
    while ($true) {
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
                    Info 'Progress saved. Run devsetup.ps1 again to carry on.'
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

        # Distinguish "already complete for this preset" from "you cleared it".
        $installable = $false
        for ($i = 0; $i -lt $Script:Cat.Count; $i++) {
            if ($Script:Inst[$i] -eq 0 -and (Test-TierIncluded $Script:Cat[$i].Tier)) { $installable = $true; break }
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
    Write-Host '    q          save and quit; run again to continue'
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
    Info "Log:      $Script:LogFile"
    Info "Progress: $Script:StateFile"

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
        Install-Winget 'Git.Git' 'Git' | Out-Null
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
    for ($p = 0; $p -le 10; $p++) {
        $st = Get-PhaseStatus $p
        $colour = 'DarkGray'
        if ($st -eq 'DONE') { $colour = 'Green' }
        if ($st -eq 'FAILED') { $colour = 'Red' }
        Write-Host ('  {0,-8} {1,-3} {2,-34} {3}' -f $st, $p, (Get-PhaseTitle $p), $st) -ForegroundColor $colour
    }
    Write-Host ''
}

function Invoke-Audit {
    $ok = 0; $missing = 0; $skipped = 0; $na = 0
    Write-Host ''
    Rule
    Write-Host ("  Audit of this machine   Windows   {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm')) -ForegroundColor Cyan
    Rule
    for ($p = 1; $p -le 10; $p++) {
        Get-Catalog $p | Out-Null
        Write-Host ''
        Write-Host "  $p. $(Get-PhaseTitle $p)" -ForegroundColor White
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na' -or $it.Check -eq 'na') {
                $na++
                Write-Host ("       -- {0,-28} not on this OS" -f $it.Name) -ForegroundColor DarkGray
            }
            elseif (Test-Check $it.Check $r[0] $r[1]) {
                $ok++
                Write-Host ("       ok {0,-28} installed" -f $it.Name) -ForegroundColor Green
            }
            elseif (Test-Skipped $p $it.Capability) {
                $skipped++
                Write-Host ("       -- {0,-28} skipped by you" -f $it.Name) -ForegroundColor DarkGray
            }
            else {
                $missing++
                Write-Host ("       .. {0,-28} missing" -f $it.Name) -ForegroundColor Yellow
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
    for ($p = 1; $p -le 10; $p++) {
        Get-Catalog $p | Out-Null
        $ok = 0; $total = 0
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na' -or $it.Check -eq 'na' -or $it.Check -eq 'never') { continue }
            if (Test-Skipped $p $it.Capability) { continue }
            $total++
            if (Test-Check $it.Check $r[0] $r[1]) { $ok++ }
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
    for ($p = 1; $p -le 10; $p++) {
        if ((Get-PhaseStatus $p) -ne 'DONE') { continue }
        Get-Catalog $p | Out-Null
        $stale = $false
        foreach ($it in $Script:Cat) {
            $r = Resolve-Capability $it.Capability
            if ($r[0] -eq 'na' -or $it.Check -eq 'never' -or $it.Check -eq 'na') { continue }
            if (Test-Skipped $p $it.Capability) { continue }
            # Out of scope for the current preset means "not yet", not "missing".
            if (-not (Test-TierIncluded $it.Tier)) { continue }
            if (-not (Test-Check $it.Check $r[0] $r[1])) { $stale = $true; break }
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
    $lines = @('# devsetup profile v1', "# os`tWindows", "# preset`t$($Script:PresetName)", 'capability`tselected')
    for ($p = 1; $p -le 10; $p++) {
        Get-Catalog $p | Out-Null
        foreach ($it in $Script:Cat) {
            $v = if (Test-Skipped $p $it.Capability) { '0' } else { '1' }
            $lines += "$($it.Capability)`t$v"
        }
    }
    Set-Content -Path $Path -Value $lines -Encoding UTF8
    Success "Profile written to $Path"
    Step 'Apply it on another machine with: devsetup.ps1 -Import <file>'
}

function Invoke-ImportProfile {
    param($Path)
    if (-not (Test-Path $Path)) { Fail "No such profile: $Path"; return }
    $count = 0
    foreach ($line in (Get-Content $Path)) {
        if ($line -match '^capability') { continue }
        if ($line -match '^#') { continue }
        if ($line -match '^([^\t]+)\t([01])$') {
            $Script:Overrides[$Matches[1]] = [int]$Matches[2]
            $count++
        }
    }
    Success "Loaded $count choices from $Path"
    Step 'Those choices now override the preset for this run.'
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
    if (Test-Path (Join-Path $Dir '.nvmrc')) { Step 'Node pinned in .nvmrc'; $need += 'lang.node22' }
    if (Test-Path (Join-Path $Dir 'package.json')) { Step 'Node project detected'; $need += 'lang.node22' }
    if (Test-Path (Join-Path $Dir 'pyproject.toml')) { Step 'Python project detected'; $need += @('lang.uv','lang.python312') }
    if (Test-Path (Join-Path $Dir 'Dockerfile')) { Step 'Dockerfile found'; $need += 'ops.docker' }
    if (Test-Path (Join-Path $Dir 'docker-compose.yml')) { Step 'Docker Compose file found'; $need += 'ops.docker' }
    if (Test-Path (Join-Path $Dir '.git')) { Step 'Git repository'; $need += @('git.core','git.gh') }

    Write-Host ''
    if ($need.Count -eq 0) {
        Info 'Nothing recognised. This check knows package.json, pyproject.toml, .nvmrc, Dockerfile and compose files.'
        return
    }

    $missing = 0
    foreach ($cap in ($need | Select-Object -Unique)) {
        $found = $false
        for ($p = 1; $p -le 10; $p++) {
            Get-Catalog $p | Out-Null
            $it = $Script:Cat | Where-Object { $_.Capability -eq $cap } | Select-Object -First 1
            if ($it) {
                $r = Resolve-Capability $cap
                if ($r[0] -ne 'na') { $found = Test-Check $it.Check $r[0] $r[1] }
                break
            }
        }
        if ($found) { Write-Host "  ok $cap" -ForegroundColor Green }
        else { Write-Host "  .. $cap  missing" -ForegroundColor Yellow; $missing++ }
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
    Write-Host '  Done' -ForegroundColor Cyan
    Rule
    Show-Status
    Invoke-Health

    if ($Script:Failures.Count -gt 0) {
        Write-Host '  These did not install. Re-run to retry them:' -ForegroundColor Yellow
        foreach ($f in $Script:Failures) { Write-Host "     - $f" }
        Write-Host ''
    }

    Write-Host '  Next steps' -ForegroundColor White
    Write-Host "     1. Reload your shell:      . `$PROFILE"
    Write-Host '     2. Sign in to GitHub:      gh auth login'
    Write-Host '     3. Add your SSH key:       type %USERPROFILE%\.ssh\id_ed25519.pub'
    Write-Host '        paste it at https://github.com/settings/keys'
    Write-Host '     4. Start local databases:  cd ~/dev/data-stack; docker compose up -d'
    Write-Host '     5. Check this machine:     devsetup.ps1 -Audit'
    Write-Host ''
    Write-Host "  Log:   $Script:LogFile"
    Write-Host "  State: $Script:StateFile"
    Write-Host ''
}

# -- Setup driver ------------------------------------------------------------
function Invoke-Setup {
    param([bool]$AskPreset)

    if ($AskPreset) { Select-Preset } else { Set-PresetLevel $Script:PresetName }

    if ((Get-PhaseStatus 0) -ne 'DONE') { Invoke-Preflight }
    else { Info 'Phase 0 already done.' }

    for ($p = 1; $p -le 10; $p++) {
        $st = Get-PhaseStatus $p
        if ($st -eq 'DONE' -or $st -eq 'SKIPPED') { continue }
        Invoke-Phase $p
    }

    Show-Summary
}

function Invoke-Reset {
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
    Write-Host '  Developer machine setup   v1.0.0' -ForegroundColor Cyan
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
        '1' { Invoke-Setup $true }
        '2' { Invoke-Audit }
        '3' { Invoke-UpdateMode }
        '4' { Invoke-Setup $false }
        '5' { $d = Read-Host '  Directory [.]'; Invoke-ProjectCheck $(if ($d) { $d } else { '.' }) }
        '6' { Invoke-Export $Script:ProfileFile }
        '7' {
            $f = Read-Host '  Profile file'
            if ($f) { Invoke-ImportProfile $f; Invoke-Setup $false }
        }
        '8' { Show-Advanced }
        default { Invoke-Setup $true }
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
    Write-Host ''
    $c = Read-Host '  Choose'
    switch ("$c") {
        '1' { $Script:DryRun = $true; Invoke-Setup $true }
        '2' {
            $n = Read-Host '  Phase number (1-10)'
            if ($n -match '^\d+$' -and [int]$n -ge 1 -and [int]$n -le 10) {
                if ((Get-PhaseStatus 0) -ne 'DONE') { Invoke-Preflight }
                Invoke-Phase ([int]$n)
                Show-Status
            }
        }
        '3' { Show-Status }
        '4' { Invoke-Verify; Show-Status }
        '5' { Invoke-Export $Script:ProfileFile }
        '6' { Invoke-Reset }
        default { Info 'Nothing chosen.' }
    }
}

function Show-Help {
    @"
devsetup.ps1 $($Script:Version) - set up a Windows developer machine

USAGE
  devsetup.ps1                       guided setup (recommended)
  devsetup.ps1 -Preset starter       starter | standard | full | ai | custom
  devsetup.ps1 -Phase 3              run just one phase
  devsetup.ps1 -Audit                what is installed, what is missing
  devsetup.ps1 -Update               update installed tools, pick which ones
  devsetup.ps1 -Project [dir]        what does this repo need
  devsetup.ps1 -Export [file]        save your choices for another machine
  devsetup.ps1 -Import <file>        apply saved choices
  devsetup.ps1 -DryRun               show the plan, change nothing
  devsetup.ps1 -Status               phase progress
  devsetup.ps1 -Verify               re-check and fix stale progress
  devsetup.ps1 -Reset                forget everything and start over
  devsetup.ps1 -Yes                  no prompts, use the preset as-is
  devsetup.ps1 -Help                 this text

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

Initialize-State

# Restore the preset from the last run.
if (-not $Preset -and $Script:State['PRESET']) {
    $Script:PresetName = $Script:State['PRESET']
}
Set-PresetLevel $Script:PresetName

if ($Help)    { Show-Help; exit 0 }
if ($Audit)   { Invoke-Audit; exit 0 }
if ($Update)  { Invoke-UpdateMode; exit 0 }
if ($Status)  { $Script:NoWrite = $true; Invoke-Verify; Show-Status; exit 0 }
if ($Verify)  { Invoke-Verify; Show-Status; exit 0 }
if ($Reset)   { Invoke-Reset; exit 0 }
if ($Project) { $m = Invoke-ProjectCheck $Project; if ($m -gt 0) { exit 4 } else { exit 0 } }
if ($Export)  { Invoke-Export $Export; exit 0 }
if ($Phase -gt 0) {
    if ((Get-PhaseStatus 0) -ne 'DONE' -and -not $Script:DryRun) { Invoke-Preflight }
    Invoke-Phase $Phase
    Show-Status
    exit 0
}
if ($Import) {
    Invoke-ImportProfile $Import
    Invoke-Setup $false
    exit 0
}

Write-Host ''
Write-Host "  Log:   $($Script:LogFile)"
Write-Host "  State: $($Script:StateFile)"
if ($Script:DryRun) { Write-Host '  DRY RUN - nothing will be installed or changed.' -ForegroundColor Yellow }

if ($Script:AssumeYes -or $env:DEVSETUP_NO_MENU) {
    Invoke-Setup $false
}
else {
    Show-Menu
}

if ($Script:Failures.Count -gt 0) { exit 1 }
for ($i = 0; $i -le 10; $i++) { if ((Get-PhaseStatus $i) -eq 'FAILED') { exit 1 } }
exit 0
