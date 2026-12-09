# Shared functions for the demo scripts. Loaded via dot-sourcing:  . "$PSScriptRoot\Common.ps1"
# Works with Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux).

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:Root      = Split-Path -Parent $PSScriptRoot
$script:StateDir  = Join-Path $script:Root '.state'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Docker    = $null
$script:IsWin     = [System.Environment]::OSVersion.Platform -eq 'Win32NT'
$script:TemplateDir = 'agent-workspace'

function Write-Step([string]$Text) { Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text)   { Write-Host "    [OK] $Text" -ForegroundColor Green }
function Write-Info([string]$Text) { Write-Host "    $Text" -ForegroundColor Gray }
function Write-Note([string]$Text) { Write-Host "    [!] $Text" -ForegroundColor Yellow }

function Write-TextFile([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Content, $script:Utf8NoBom)
}

function ConvertTo-Hashtable($Object) {
    $map = [ordered]@{}
    if ($null -eq $Object) { return $map }
    foreach ($p in $Object.PSObject.Properties) { $map[$p.Name] = $p.Value }
    return $map
}

# Reads a JSON file from .state\ as an ordered hashtable (empty if missing)
function Read-State([string]$Name) {
    $path = Join-Path $script:StateDir $Name
    if (-not (Test-Path $path)) { return [ordered]@{} }
    return ConvertTo-Hashtable ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json)
}

function Write-State([string]$Name, $Map) {
    Write-TextFile (Join-Path $script:StateDir $Name) (([pscustomobject]$Map) | ConvertTo-Json -Depth 5)
}

function Get-Value($Map, [string]$Key, $Default = '') {
    if ($Map.Contains($Key) -and "$($Map[$Key])" -ne '') { return $Map[$Key] }
    return $Default
}

function Read-DemoConfig([string]$Path) {
    if (-not $Path) { $Path = Join-Path $script:Root 'demo.config.json' }
    if (-not (Test-Path $Path)) { throw "Configuration file not found: $Path" }
    try {
        return ([System.IO.File]::ReadAllText((Resolve-Path $Path).Path) | ConvertFrom-Json)
    } catch {
        throw "Configuration file $Path is not valid JSON: $($_.Exception.Message)"
    }
}

# Fills {{PLACEHOLDER}} values in a text file (agent prompts)
function Expand-Template([string]$Path, [hashtable]$Values) {
    $text = [System.IO.File]::ReadAllText($Path)
    foreach ($k in $Values.Keys) { $text = $text.Replace("{{$k}}", [string]$Values[$k]) }
    return $text.Trim()
}

function New-RandomHex([int]$Bytes = 32) {
    $buf = New-Object byte[] $Bytes
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($buf)
    $rng.Dispose()
    return -join ($buf | ForEach-Object { $_.ToString('x2') })
}

# Random password that satisfies the Coder and OpenProject password rules
function New-RandomPassword {
    return "Demo-$((New-RandomHex 12).Substring(0, 20))-A1!"
}

function ConvertFrom-SecureStringPlain([System.Security.SecureString]$Secure) {
    if ($null -eq $Secure -or $Secure.Length -eq 0) { return '' }
    $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

# Asks for a secret without echoing it. Returns '' when skipped or when no console is available.
function Read-SecretInput([string]$Prompt) {
    try { return ConvertFrom-SecureStringPlain (Read-Host -Prompt $Prompt -AsSecureString) }
    catch { return '' }
}

# GitHub token: parameter > "gh auth token" > interactive prompt
function Resolve-GitHubToken([System.Security.SecureString]$Token) {
    $plain = ConvertFrom-SecureStringPlain $Token
    if ($plain) { return $plain }
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    if ($gh) {
        $out = @(Invoke-Native $gh.Source @('auth', 'token') -AllowFail)
        if ($LASTEXITCODE -eq 0 -and $out.Count -and "$($out[0])".Trim()) {
            Write-Info 'Using the token of the GitHub CLI login (gh auth token).'
            return "$($out[0])".Trim()
        }
    }
    $plain = Read-SecretInput 'GitHub token (Contents + Pull requests: read & write on the target repo)'
    if (-not $plain) { throw 'No GitHub token. Pass -GitHubToken, run "gh auth login" or enter a token when prompted.' }
    return $plain
}

function Get-GitHubHeaders([string]$Token) {
    return @{ Authorization = "Bearer $Token"; Accept = 'application/vnd.github+json'; 'User-Agent' = 'coder-agents-demo' }
}

# Runs a native program, returns stdout+stderr lines and throws on a non-zero exit code.
function Invoke-Native {
    param(
        [Parameter(Mandatory)] [string]$FilePath,
        [string[]]$Arguments = @(),
        [switch]$AllowFail
    )
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    if ($code -ne 0 -and -not $AllowFail) {
        $tail = ($output | Select-Object -Last 25) -join "`n"
        throw "Command failed (exit $code): $FilePath $($Arguments -join ' ')`n$tail"
    }
    $global:LASTEXITCODE = $code
    return $output
}

function Get-RancherBin {
    if (-not $script:IsWin) { return $null }
    foreach ($p in @("$env:ProgramFiles\Rancher Desktop\resources\resources\win32\bin",
                     "$env:LOCALAPPDATA\Programs\Rancher Desktop\resources\resources\win32\bin")) {
        if (Test-Path (Join-Path $p 'rdctl.exe')) { return $p }
    }
    return $null
}

function Initialize-Docker($Config) {
    $cmd = Get-Command docker -ErrorAction SilentlyContinue
    if ($cmd) {
        $script:Docker = $cmd.Source
    } else {
        $rdBin = Get-RancherBin
        if (-not $rdBin) { throw 'docker was not found. Install a Docker engine with Compose v2 (Docker Desktop, Rancher Desktop with dockerd/moby, or Docker Engine).' }
        $script:Docker = Join-Path $rdBin 'docker.exe'
    }
    if ($Config -and $Config.docker.host) {
        $env:DOCKER_HOST = $Config.docker.host
        Remove-Item Env:DOCKER_CONTEXT -ErrorAction SilentlyContinue
    }
}

function Test-DockerEngine {
    $null = Invoke-Native $script:Docker @('version', '--format', '{{.Server.Version}}') -AllowFail
    return ($LASTEXITCODE -eq 0)
}

# Makes sure a Docker engine is reachable. On Windows it falls back to the default engine pipe
# (e.g. a stale Docker Desktop context while Rancher Desktop is running) and can start Rancher Desktop.
function Start-DockerEngine($Config) {
    Initialize-Docker $Config
    if (Test-DockerEngine) { return }
    if ($Config.docker.host) { throw "No Docker engine reachable at docker.host = $($Config.docker.host)." }

    if ($script:IsWin) {
        $env:DOCKER_HOST = 'npipe:////./pipe/docker_engine'
        if (Test-DockerEngine) {
            Write-Note 'The current docker context is not reachable; using the default engine pipe. Set docker.host in demo.config.json to make this explicit.'
            return
        }
        Remove-Item Env:DOCKER_HOST -ErrorAction SilentlyContinue

        $rdBin = Get-RancherBin
        if ($rdBin) {
            Write-Info 'Docker engine not reachable - starting Rancher Desktop (dockerd/moby, Kubernetes off) ...'
            Start-Process -FilePath (Join-Path $rdBin 'rdctl.exe') -ArgumentList @('start', '--container-engine.name=moby', '--kubernetes.enabled=false') -WindowStyle Hidden | Out-Null
            $env:DOCKER_HOST = 'npipe:////./pipe/docker_engine'
            $deadline = (Get-Date).AddMinutes(6)
            while ((Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 5
                if (Test-DockerEngine) { Write-Host ''; return }
                Write-Host '.' -NoNewline
            }
            throw 'Rancher Desktop was not ready after 6 minutes. Open Rancher Desktop and check that the container engine is dockerd (moby).'
        }
    }
    throw 'No Docker engine reachable. Start Docker Desktop, Rancher Desktop (dockerd/moby) or the Docker service and try again.'
}

# Detects the group id that owns the Docker socket inside the engine VM (see "group_add" in
# https://coder.com/docs/install/server/docker)
function Get-DockerSocketGid($Config) {
    $image = "postgres:$($Config.versions.postgres)"
    $sock = $Config.docker.socketPath
    $out = Invoke-Native $script:Docker @('run', '--rm', '--entrypoint', 'stat', '-v', "${sock}:/var/run/docker.sock", $image, '-c', '%g', '/var/run/docker.sock')
    $gid = "$($out | Select-Object -Last 1)".Trim()
    if ($gid -notmatch '^\d+$') { throw "Could not detect the Docker socket group: $gid" }
    return $gid
}

function Test-PortInUse([int]$Port) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync('127.0.0.1', $Port)
        return ($task.Wait(1000) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

# Exposes all values used by docker-compose.yml as process environment variables (no .env file).
function Set-ComposeEnvironment($Config, $Secrets, [string]$DockerGid) {
    $vars = @{
        STACK_NAME                       = $Config.stack.name
        CODER_VERSION                    = $Config.versions.coder
        OPENPROJECT_VERSION              = $Config.versions.openProject
        POSTGRES_VERSION                 = $Config.versions.postgres
        CODER_PORT                       = "$($Config.stack.coderPort)"
        OPENPROJECT_PORT                 = "$($Config.stack.openProjectPort)"
        NETWORK_SUBNET                   = $Config.stack.networkSubnet
        WORKSPACE_IMAGE                  = $Config.stack.workspaceImage
        DOCKER_SOCKET                    = $Config.docker.socketPath
        DOCKER_GID                       = $DockerGid
        CODER_TELEMETRY_ENABLE           = "$($Config.coder.telemetry)".ToLower()
        CODER_LOG_JSON                   = "$($Config.coder.logJson)".ToLower()
        CODER_CHAT_DEBUG_LOGGING_ENABLED = "$($Config.coder.chatDebugLogging)".ToLower()
        OP_ADMIN_NAME                    = $Config.admin.fullName
        OP_ADMIN_EMAIL                   = $Config.admin.email
        POSTGRES_PASSWORD                = Get-Value $Secrets 'postgresPassword'
        OP_SECRET_KEY_BASE               = Get-Value $Secrets 'openProjectSecretKeyBase'
        OP_ADMIN_PASSWORD                = Get-Value $Secrets 'adminPassword'
    }
    foreach ($k in $vars.Keys) { Set-Item -Path "Env:$k" -Value ([string]$vars[$k]) }
}

function Invoke-Compose {
    param([string[]]$Arguments, [switch]$AllowFail)
    $base = @('compose', '--project-directory', $script:Root, '-f', (Join-Path $script:Root 'docker-compose.yml'))
    $override = Join-Path $script:StateDir 'compose.override.yml'
    if (Test-Path $override) { $base += @('-f', $override) }
    return Invoke-Native $script:Docker ($base + $Arguments) -AllowFail:$AllowFail
}

function Invoke-CoderCli {
    param([string[]]$Arguments, [string]$SessionToken, [hashtable]$ExtraEnv = @{}, [switch]$AllowFail, [string]$Shell = '')
    $a = @('exec', '-T', '-e', 'CODER_URL=http://localhost:7080', '-e', "CODER_SESSION_TOKEN=$SessionToken")
    foreach ($k in $ExtraEnv.Keys) { $a += @('-e', "$k=$($ExtraEnv[$k])") }
    $a += 'coder'
    if ($Shell) { $a += @('sh', '-c', $Shell) } else { $a += (@('coder') + $Arguments) }
    return Invoke-Compose $a -AllowFail:$AllowFail
}

# Loads config + state and prepares Docker/Compose for the stop/reset scripts
function Initialize-ExistingStack([string]$ConfigFile) {
    $config = Read-DemoConfig $ConfigFile
    Initialize-Docker $config
    $secrets = Read-State 'secrets.json'
    $runtime = Read-State 'runtime.json'
    if ($runtime.Contains('dockerHost') -and $runtime['dockerHost'] -and -not $config.docker.host) {
        $env:DOCKER_HOST = $runtime['dockerHost']
    }
    Set-ComposeEnvironment $config $secrets (Get-Value $runtime 'dockerGid' '0')
    return @{ Config = $config; Secrets = $secrets; Runtime = $runtime }
}

function Wait-Http {
    param([string]$Url, [string]$Name, [int]$TimeoutMinutes = 5)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $first = $true
    while ((Get-Date) -lt $deadline) {
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 5
            if ($r.StatusCode -ge 200 -and $r.StatusCode -lt 400) {
                if (-not $first) { Write-Host '' }
                return
            }
        } catch { }
        if ($first) { Write-Host "    waiting for $Name " -NoNewline -ForegroundColor Gray; $first = $false }
        Write-Host '.' -NoNewline -ForegroundColor Gray
        Start-Sleep -Seconds 5
    }
    Write-Host ''
    throw "$Name is not reachable after $TimeoutMinutes minutes ($Url)."
}

function Invoke-Json {
    param([string]$Method = 'GET', [string]$Url, $Body = $null, [hashtable]$Headers = @{})
    $params = @{ Method = $Method; Uri = $Url; Headers = $Headers; UseBasicParsing = $true; TimeoutSec = 60 }
    if ($null -ne $Body) {
        $params.ContentType = 'application/json; charset=utf-8'
        $params.Body = [System.Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress))
    }
    return Invoke-RestMethod @params
}

function Get-HttpStatus {
    param([string]$Url, [hashtable]$Headers = @{})
    try {
        $r = Invoke-WebRequest -Uri $Url -Headers $Headers -UseBasicParsing -TimeoutSec 10
        return [int]$r.StatusCode
    } catch {
        if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        return 0
    }
}

# Returns the items of an API list response, one per pipeline object, independent of the PowerShell version:
# - Windows PowerShell 5.1 returns a JSON array from Invoke-RestMethod as ONE nested array object
# - PowerShell 7 enumerates it, so a one-element array arrives as a single item
# - some APIs wrap the list in an object field (e.g. {"workspaces": [...]})
function Get-ListItems($Response, [string[]]$Fields = @()) {
    if ($null -eq $Response) { return }
    if ($Response -is [System.Array]) {
        foreach ($r in $Response) { Get-ListItems $r $Fields }
        return
    }
    foreach ($f in $Fields) {
        $p = $Response.PSObject.Properties[$f]
        if ($p) {
            if ($null -ne $p.Value) { foreach ($item in @($p.Value)) { $item } }
            return
        }
    }
    # No wrapper field: the response itself is a single list item
    $Response
}

# JSON strings are valid YAML scalars - safe quoting for arbitrary values
function ConvertTo-YamlString([string]$Value) {
    return ($Value | ConvertTo-Json -Compress)
}

function Get-OpenProjectAuthHeader([string]$Token) {
    $basic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("apikey:$Token"))
    return "Basic $basic"
}

function Get-CoderSession([string]$CoderUrl, [string]$Email, [string]$Password) {
    $login = Invoke-Json -Method POST -Url "$CoderUrl/api/v2/users/login" -Body @{ email = $Email; password = $Password }
    return $login.session_token
}

function Get-Urls($Config) {
    return @{
        Coder       = "http://localhost:$($Config.stack.coderPort)"
        OpenProject = "http://localhost:$($Config.stack.openProjectPort)"
    }
}
