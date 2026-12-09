<#
.SYNOPSIS
  Starts the demo "OpenProject ticket -> Coder Agents -> GitHub pull request".

.DESCRIPTION
  - checks the Docker engine (starts Rancher Desktop on Windows if needed)
  - reads demo.config.json and generates local secrets in .state\ (git-ignored)
  - checks GitHub access to the target repository
  - builds the workspace image, starts Coder (+ PostgreSQL) and OpenProject
  - sets up OpenProject: project, agent user, review status, tickets, API token
  - sets up Coder: admin, AI provider + model for Coder Agents, system prompt, policies,
    OpenProject MCP server, user secrets (GH_TOKEN, OPENPROJECT_API_TOKEN), workspace template
  The script is idempotent: running it again restores the desired state.

  Secrets are never read from or written to an .env file:
  - the AI provider key is stored only in the Coder control plane,
  - the GitHub and OpenProject tokens are stored only as Coder user secrets,
  - generated infrastructure secrets (database password, admin password, ...) stay in .state\.

.PARAMETER ConfigFile
  Path to the configuration file. Default: demo.config.json in the repository root.

.PARAMETER GitHubRepository
  Target repository (owner/name). Overrides github.repository from the configuration.

.PARAMETER BaseBranch
  Base branch of the target repository. Overrides github.baseBranch from the configuration.
  When the repository is remembered from a previous run, its base branch is remembered too.

.PARAMETER AiApiKey
  API key of the AI provider. Only needed on the first run or to replace the key.
  If the provider does not exist yet and no key is given, the script prompts for it.

.PARAMETER GitHubToken
  GitHub token with Contents + Pull requests (read & write) on the target repository.
  Default: the token of the GitHub CLI login (gh auth token), otherwise a prompt.

.PARAMETER AdminPassword
  Password for the Coder and OpenProject admin. Only used on the first run; a random
  password is generated if omitted. It is shown at the end and written to .state\access.txt.

.PARAMETER GitHubOAuthClientId
  Optional: client ID of a GitHub OAuth app for Coder External Auth (git tab in the chat).

.PARAMETER GitHubOAuthClientSecret
  Optional: client secret of that GitHub OAuth app.

.PARAMETER SkipBuild
  Does not rebuild the workspace image (faster on repeated starts).

.PARAMETER NoBrowser
  Does not open browser tabs at the end.

.EXAMPLE
  .\scripts\Start-Demo.ps1 -GitHubRepository my-org/todo-api

.EXAMPLE
  .\scripts\Start-Demo.ps1 -SkipBuild -NoBrowser
#>
[CmdletBinding()]
param(
    [string]$ConfigFile,
    [string]$GitHubRepository,
    [string]$BaseBranch,
    [System.Security.SecureString]$AiApiKey,
    [System.Security.SecureString]$GitHubToken,
    [System.Security.SecureString]$AdminPassword,
    [string]$GitHubOAuthClientId,
    [System.Security.SecureString]$GitHubOAuthClientSecret,
    [switch]$SkipBuild,
    [switch]$NoBrowser
)

. "$PSScriptRoot\Common.ps1"
$started = Get-Date

Write-Host ''
Write-Host '  Demo: OpenProject ticket -> Coder Agents -> GitHub pull request' -ForegroundColor White
Write-Host '  ---------------------------------------------------------------' -ForegroundColor DarkGray

$cfg  = Read-DemoConfig $ConfigFile
$urls = Get-Urls $cfg

Write-Step '1/8  Docker engine'
Start-DockerEngine $cfg
$engine = @(Invoke-Native $script:Docker @('info', '--format', '{{.OperatingSystem}} | Docker {{.ServerVersion}} | {{.NCPU}} CPU'))[0]
Write-Ok $engine
$null = Invoke-Native $script:Docker @('compose', 'version')
$memBytes = [int64]@(Invoke-Native $script:Docker @('info', '--format', '{{.MemTotal}}'))[0]
Write-Ok ('Memory available to containers: {0:N1} GB' -f ($memBytes / 1GB))
if ($memBytes -lt ([int64]$cfg.docker.minMemoryGB * 1GB)) {
    Write-Note "Only $([math]::Round($memBytes / 1GB, 1)) GB of memory. Recommended: >= $($cfg.docker.minMemoryGB) GB for the container VM."
}

Write-Step '2/8  Configuration and local secrets'
New-Item -ItemType Directory -Force -Path $script:StateDir | Out-Null
$runtime = Read-State 'runtime.json'
$secrets = Read-State 'secrets.json'

# Target repository: parameter > configuration > previous run > prompt
$repo = $GitHubRepository
if (-not $repo) { $repo = $cfg.github.repository }
if (-not $repo) { $repo = Get-Value $runtime 'githubRepository' }
if (-not $repo) {
    try { $repo = (Read-Host 'Target GitHub repository (owner/name)').Trim() } catch { $repo = '' }
}
if ($repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
    throw 'The target repository must have the form owner/name. Set github.repository in demo.config.json or pass -GitHubRepository.'
}
# Base branch: parameter > previous run (same repository, not set in the configuration) > configuration
$baseBranch = $BaseBranch
if (-not $baseBranch -and -not $cfg.github.repository -and $repo -eq (Get-Value $runtime 'githubRepository')) {
    $baseBranch = Get-Value $runtime 'baseBranch'
}
if (-not $baseBranch) { $baseBranch = $cfg.github.baseBranch }
if (-not $baseBranch) { throw 'github.baseBranch is empty in demo.config.json.' }

# Generated secrets (created once, reused on every run)
if (-not (Get-Value $secrets 'postgresPassword'))         { $secrets['postgresPassword'] = New-RandomHex 24 }
if (-not (Get-Value $secrets 'openProjectSecretKeyBase')) { $secrets['openProjectSecretKeyBase'] = New-RandomHex 64 }
if (-not (Get-Value $secrets 'openProjectAgentPassword')) { $secrets['openProjectAgentPassword'] = New-RandomPassword }
$adminPlain = ConvertFrom-SecureStringPlain $AdminPassword
if (-not (Get-Value $secrets 'adminPassword')) {
    if ($adminPlain) { $secrets['adminPassword'] = $adminPlain } else { $secrets['adminPassword'] = New-RandomPassword }
} elseif ($adminPlain -and $adminPlain -ne $secrets['adminPassword']) {
    Write-Note '-AdminPassword is ignored: the admin already exists. Change the password in Coder/OpenProject or run Stop-Demo.ps1 -Purge.'
}
$adminPass = $secrets['adminPassword']

# Optional: GitHub External Auth (OAuth app) - https://coder.com/docs/admin/external-auth
$oauthSecretPlain = ConvertFrom-SecureStringPlain $GitHubOAuthClientSecret
if ($GitHubOAuthClientId -and $oauthSecretPlain) {
    $secrets['githubOAuthClientId'] = $GitHubOAuthClientId
    $secrets['githubOAuthClientSecret'] = $oauthSecretPlain
} elseif ($GitHubOAuthClientId -or $oauthSecretPlain) {
    throw 'Pass both -GitHubOAuthClientId and -GitHubOAuthClientSecret.'
}
$overridePath = Join-Path $script:StateDir 'compose.override.yml'
if ((Get-Value $secrets 'githubOAuthClientId') -and (Get-Value $secrets 'githubOAuthClientSecret')) {
    Write-TextFile $overridePath @"
services:
  coder:
    environment:
      CODER_EXTERNAL_AUTH_0_ID: primary-github
      CODER_EXTERNAL_AUTH_0_TYPE: github
      CODER_EXTERNAL_AUTH_0_CLIENT_ID: $(ConvertTo-YamlString $secrets['githubOAuthClientId'])
      CODER_EXTERNAL_AUTH_0_CLIENT_SECRET: $(ConvertTo-YamlString $secrets['githubOAuthClientSecret'])
"@
    Write-Ok "GitHub External Auth enabled (callback: $($urls.Coder)/external-auth/primary-github/callback)"
} else {
    Remove-Item $overridePath -ErrorAction SilentlyContinue
}
Write-State 'secrets.json' $secrets

$dockerGid = Get-DockerSocketGid $cfg
$runtime['dockerGid'] = $dockerGid
$runtime['dockerHost'] = "$env:DOCKER_HOST"
Write-State 'runtime.json' $runtime
Set-ComposeEnvironment $cfg $secrets $dockerGid
Write-Ok "Repository $repo (base branch $baseBranch), Docker socket group $dockerGid, secrets in .state\"

Write-Step '3/8  GitHub access'
$ghToken = Resolve-GitHubToken $GitHubToken
$ghHeaders = Get-GitHubHeaders $ghToken
$repoStatus = Get-HttpStatus "https://api.github.com/repos/$repo" $ghHeaders
if ($repoStatus -ne 200) { throw "GitHub repository $repo is not accessible (HTTP $repoStatus). Check the token permissions or create it with scripts\New-SampleRepo.ps1." }
$branchStatus = Get-HttpStatus "https://api.github.com/repos/$repo/branches/$baseBranch" $ghHeaders
if ($branchStatus -ne 200) { throw "Branch '$baseBranch' not found in $repo (HTTP $branchStatus). Check github.baseBranch." }
# Remember the validated repository for later runs and for Reset-Demo.ps1
$runtime['githubRepository'] = $repo
$runtime['baseBranch'] = $baseBranch
Write-State 'runtime.json' $runtime
Write-Ok "Repository reachable: https://github.com/$repo"

Write-Step '4/8  Workspace image'
if ($SkipBuild) {
    Write-Info 'skipped (-SkipBuild)'
} else {
    $null = Invoke-Compose @('--profile', 'build', 'build', 'workspace-image')
    Write-Ok "$($cfg.stack.workspaceImage) built"
}

Write-Step '5/8  Containers'
$running = @(Invoke-Native $script:Docker @('ps', '--filter', "label=com.docker.compose.project=$($cfg.stack.name)", '--format', '{{.Names}}') | Where-Object { $_ })
if ($running.Count -eq 0) {
    foreach ($port in @([int]$cfg.stack.coderPort, [int]$cfg.stack.openProjectPort)) {
        if (Test-PortInUse $port) { throw "Port $port is already in use. Stop the other service or change stack.coderPort / stack.openProjectPort in demo.config.json." }
    }
}
# An existing network with a different subnet (e.g. after changing stack.networkSubnet) must be recreated
$subnet = "$(Invoke-Native $script:Docker @('network', 'inspect', $cfg.stack.name, '--format', '{{range .IPAM.Config}}{{.Subnet}}{{end}}') -AllowFail)".Trim()
if ($LASTEXITCODE -eq 0 -and $subnet -and $subnet -ne $cfg.stack.networkSubnet) {
    throw "Network '$($cfg.stack.name)' uses subnet $subnet instead of $($cfg.stack.networkSubnet). Run .\scripts\Stop-Demo.ps1 -Remove, then start again."
}
$null = Invoke-Compose @('up', '-d', '--remove-orphans', 'database', 'coder', 'openproject')
Write-Ok 'running: database, coder, openproject'

Write-Step '6/8  OpenProject (the first start takes a few minutes)'
Wait-Http "$($urls.OpenProject)/health_checks/default" 'OpenProject' 15
$opToken = Get-Value $secrets 'openProjectAgentToken'
$createToken = '1'
if ($opToken -and ((Get-HttpStatus "$($urls.OpenProject)/api/v3/users/me" @{ Authorization = (Get-OpenProjectAuthHeader $opToken) }) -eq 200)) {
    $createToken = '0'
}
$ticketsFile = Join-Path $script:Root $cfg.openproject.ticketsFile
if (-not (Test-Path $ticketsFile)) { throw "Tickets file not found: $ticketsFile (openproject.ticketsFile)" }
$null = Invoke-Compose @('cp', $ticketsFile, 'openproject:/tmp/demo-tickets.json')
$op = $cfg.openproject
$seedOut = Invoke-Compose @('exec', '-T',
    '-e', "OP_PROJECT_IDENTIFIER=$($op.project.identifier)",
    '-e', "OP_PROJECT_NAME=$($op.project.name)",
    '-e', "OP_PROJECT_DESCRIPTION=Demo: OpenProject ticket -> Coder Agents -> pull request on github.com/$repo",
    '-e', "OP_AGENT_LOGIN=$($op.agentUser.login)",
    '-e', "OP_AGENT_FIRSTNAME=$($op.agentUser.firstName)",
    '-e', "OP_AGENT_LASTNAME=$($op.agentUser.lastName)",
    '-e', "OP_AGENT_EMAIL=$($op.agentUser.email)",
    '-e', "OP_AGENT_PASSWORD=$($secrets['openProjectAgentPassword'])",
    '-e', "OP_REVIEW_STATUS=$($op.reviewStatus)",
    '-e', 'OP_TICKETS_FILE=/tmp/demo-tickets.json',
    '-e', "OP_LANGUAGE=$($op.language)",
    '-e', "OP_CREATE_TOKEN=$createToken",
    'openproject', 'bash', '-lc', 'cd /app && bundle exec rails runner /seed/seed.rb')
$seed = @{}
foreach ($line in $seedOut) {
    if ($line -match '^\[seed\] (.*)$') { Write-Info $Matches[1] }
    if ($line -match '^(OP_[A-Z_]+)=(.*)$') { $seed[$Matches[1]] = $Matches[2].Trim() }
}
if ($seed.ContainsKey('OP_AGENT_TOKEN')) {
    $secrets['openProjectAgentToken'] = $seed['OP_AGENT_TOKEN']
    Write-State 'secrets.json' $secrets
}
$opToken = Get-Value $secrets 'openProjectAgentToken'
if (-not $opToken) { throw "No OpenProject API token received. Seed output:`n$($seedOut -join "`n")" }
$runtime['firstTicketId'] = Get-Value $seed 'OP_FIRST_TICKET_ID' '?'
Write-State 'runtime.json' $runtime
$opAuth = Get-OpenProjectAuthHeader $opToken

$mcpInit = @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'demo-setup'; version = '1' } } }
try {
    $mcp = Invoke-Json -Method POST -Url "$($urls.OpenProject)/mcp" -Body $mcpInit -Headers @{ Authorization = $opAuth; Accept = 'application/json, text/event-stream' }
    Write-Ok "OpenProject MCP server responds ($($mcp.result.serverInfo.name))"
} catch {
    Write-Note "OpenProject MCP server at $($urls.OpenProject)/mcp is not reachable - the agent falls back to op-ticket. ($($_.Exception.Message))"
}
Write-Ok "Project '$($op.project.name)', user '$($op.agentUser.login)' and tickets are ready"

Write-Step '7/8  Coder'
$coderUrl = $urls.Coder
Wait-Http "$coderUrl/healthz" 'Coder' 4
if ((Get-HttpStatus "$coderUrl/api/v2/users/first") -ne 200) {
    $null = Invoke-Json -Method POST -Url "$coderUrl/api/v2/users/first" -Body @{
        email = $cfg.admin.email; username = $cfg.admin.username; name = $cfg.admin.fullName; password = $adminPass; trial = $false
    }
    Write-Ok "Admin user created: $($cfg.admin.username) (role Owner)"
}
$session = Get-CoderSession $coderUrl $cfg.admin.email $adminPass
$h = @{ 'Coder-Session-Token' = $session }

$orgs = Get-ListItems (Invoke-Json -Url "$coderUrl/api/v2/organizations" -Headers $h) @('organizations')
$org = $orgs | Where-Object { $_.is_default } | Select-Object -First 1
if (-not $org) { $org = $orgs | Select-Object -First 1 }

# 7a) AI provider (deployment-wide) and model (per organization) for Coder Agents
#     https://coder.com/docs/coder-agents/getting-started  |  https://coder.com/docs/coder-agents/models
$pv = $cfg.ai.provider
$md = $cfg.ai.model
$providers = Get-ListItems (Invoke-Json -Url "$coderUrl/api/v2/ai/providers" -Headers $h) @('providers')
$provider = $providers | Where-Object { $_.name -eq $pv.name } | Select-Object -First 1
$apiKey = ConvertFrom-SecureStringPlain $AiApiKey
if (-not $provider -and -not $apiKey) {
    $apiKey = Read-SecretInput "API key for AI provider '$($pv.displayName)' (input hidden, empty = skip)"
}
if ($provider -and $apiKey) {
    # Update is PATCH; api_keys describes the desired state (entry without id = new key, old keys are replaced)
    $null = Invoke-Json -Method PATCH -Url "$coderUrl/api/v2/ai/providers/$($provider.id)" -Headers $h -Body @{
        display_name = $pv.displayName; base_url = $pv.baseUrl; enabled = $true; api_keys = @(@{ api_key = $apiKey })
    }
    Write-Ok "AI provider '$($pv.name)' updated with the new key"
} elseif (-not $provider -and $apiKey) {
    $provider = Invoke-Json -Method POST -Url "$coderUrl/api/v2/ai/providers" -Headers $h -Body @{
        name = $pv.name; type = $pv.type; display_name = $pv.displayName; base_url = $pv.baseUrl; api_keys = @($apiKey); enabled = $true
    }
    Write-Ok "AI provider '$($pv.name)' created (the key is stored only in the control plane)"
} elseif ($provider) {
    Write-Ok "AI provider '$($pv.name)' exists (pass -AiApiKey to replace the key)"
}
$apiKey = $null
if ($provider) {
    $models = Get-ListItems (Invoke-Json -Url "$coderUrl/api/v2/organizations/$($org.id)/chats/models" -Headers $h) @('models')
    if (-not ($models | Where-Object { $_.model -eq $md.id } | Select-Object -First 1)) {
        $null = Invoke-Json -Method POST -Url "$coderUrl/api/v2/organizations/$($org.id)/chats/models" -Headers $h -Body @{
            ai_provider_id = $provider.id; model = $md.id; display_name = $md.displayName
            context_limit = [int]$md.contextLimit; is_default = $true; enabled = $true
        }
        Write-Ok "Model '$($md.displayName)' ($($md.id)) set as default for organization '$($org.name)'"
    } else {
        Write-Ok "Model '$($md.id)' is configured"
    }
} else {
    Write-Note 'No AI provider configured - Coder Agents has no model yet. Run the script again with -AiApiKey.'
}

# 7b) Deployment-wide system prompt and plan-mode instructions
#     https://coder.com/docs/coder-agents/platform-controls
$promptValues = @{
    RESPONSE_LANGUAGE = $cfg.ai.responseLanguage
    BASE_BRANCH       = $baseBranch
    BRANCH_PREFIX     = $cfg.github.branchPrefix
    REVIEW_STATUS     = $op.reviewStatus
}
$agentsDir = Join-Path $script:Root 'coder/agents'
$null = Invoke-Json -Method PUT -Url "$coderUrl/api/v2/chats/config/system-prompt" -Headers $h -Body @{
    system_prompt = (Expand-Template (Join-Path $agentsDir 'system-prompt.md') $promptValues); include_default_system_prompt = $true
}
$null = Invoke-Json -Method PUT -Url "$coderUrl/api/v2/chats/config/plan-mode-instructions" -Headers $h -Body @{
    plan_mode_instructions = (Expand-Template (Join-Path $agentsDir 'plan-mode-instructions.md') $promptValues)
}
Write-Ok 'System prompt and plan-mode instructions set'

# 7c) Lifecycle: autostop fallback for agent workspaces whose template has no autostop, chat retention
$ttlMs = [int64]([double]$cfg.coder.agentWorkspaceTtlHours * 3600 * 1000)
$null = Invoke-Json -Method PUT -Url "$coderUrl/api/v2/chats/config/workspace-ttl" -Headers $h -Body @{ workspace_ttl_ms = $ttlMs }
$null = Invoke-Json -Method PUT -Url "$coderUrl/api/v2/chats/config/retention-days" -Headers $h -Body @{ retention_days = [int]$cfg.coder.chatRetentionDays }
Write-Ok "Lifecycle: agent workspace TTL $($cfg.coder.agentWorkspaceTtlHours) h, archived chats kept $($cfg.coder.chatRetentionDays) days"

# 7d) OpenProject MCP server, registered centrally per organization
#   force_on       -> active in every chat, users cannot deselect it
#   tool_deny_list -> raw tool names; the agent may read, comment and set the status, nothing else listed
#   model_intent   -> the model explains every tool call in plain text (openproject.mcp.modelIntent).
#                     Off by default: in Coder v2.40.0 it turns tools without parameters (list_statuses,
#                     current_user, list_types) into an invalid JSON schema that Anthropic rejects (HTTP 400).
#   https://coder.com/docs/coder-agents/platform-controls/mcp-servers
$mcpDeny = @($op.mcp.toolDenyList)
$mcpBody = @{
    display_name       = 'OpenProject'
    slug               = 'openproject'
    description        = "Read, comment and move tickets of the OpenProject project '$($op.project.name)'"
    transport          = 'streamable_http'
    url                = 'http://openproject/mcp'
    auth_type          = 'api_key'
    api_key_header     = 'Authorization'
    api_key_value      = $opAuth
    tool_deny_list     = $mcpDeny
    availability       = 'force_on'
    enabled            = $true
    model_intent       = [bool]$op.mcp.modelIntent
    allow_in_plan_mode = $true
}
$mcpServers = Get-ListItems (Invoke-Json -Url "$coderUrl/api/v2/organizations/$($org.id)/mcp-servers" -Headers $h) @('mcp_servers', 'servers')
$mcpServer = $mcpServers | Where-Object { $_.slug -eq 'openproject' } | Select-Object -First 1
if ($mcpServer) {
    $null = Invoke-Json -Method PATCH -Url "$coderUrl/api/v2/organizations/$($org.id)/mcp-servers/$($mcpServer.id)" -Headers $h -Body $mcpBody
    Write-Ok "MCP server 'openproject' updated (force_on, $($mcpDeny.Count) tools denied)"
} else {
    $null = Invoke-Json -Method POST -Url "$coderUrl/api/v2/organizations/$($org.id)/mcp-servers" -Headers $h -Body $mcpBody
    Write-Ok "MCP server 'openproject' created (force_on, $($mcpDeny.Count) tools denied)"
}

# 7e) Tokens as Coder user secrets -> environment variables in all workspaces of the admin
#     https://coder.com/docs/workspaces/user-secrets
$userSecrets = @(
    @{ Name = 'github-token';      Env = 'GH_TOKEN';              Value = $ghToken; Description = "GitHub token for $repo (clone, push, pull requests)" },
    @{ Name = 'openproject-token'; Env = 'OPENPROJECT_API_TOKEN'; Value = $opToken; Description = 'OpenProject API token of the agent user (op-ticket fallback)' }
)
foreach ($s in $userSecrets) {
    $shell = "coder secret delete $($s.Name) --yes >/dev/null 2>&1; printf %s `"`$SECRET_VALUE`" | coder secret create $($s.Name) --env $($s.Env) --description `"$($s.Description)`""
    $null = Invoke-CoderCli -SessionToken $session -ExtraEnv @{ SECRET_VALUE = $s.Value } -Shell $shell
    Write-Ok "User secret '$($s.Name)' ($($s.Env)) set"
}
$ghToken = $null

# 7f) Workspace template (variables come from demo.config.json, no secrets)
$tpl = $cfg.coder.templateName
$vars = [ordered]@{
    workspace_image        = $cfg.stack.workspaceImage
    docker_network         = $cfg.stack.name
    coder_internal_url     = 'http://coder:7080'
    github_repo            = $repo
    base_branch            = $baseBranch
    branch_prefix          = $cfg.github.branchPrefix
    openproject_url        = 'http://openproject'
    openproject_public_url = $urls.OpenProject
    openproject_project    = $op.project.identifier
    review_status          = $op.reviewStatus
    response_language      = $cfg.ai.responseLanguage
}
$yaml = foreach ($k in $vars.Keys) { "${k}: $(ConvertTo-YamlString ([string]$vars[$k]))" }
$varsFile = Join-Path $script:StateDir 'template-vars.yaml'
Write-TextFile $varsFile (($yaml -join "`n") + "`n")
$null = Invoke-Compose @('cp', $varsFile, 'coder:/tmp/template-vars.yaml')
Write-Info "coder templates push $tpl ... (downloads Terraform providers and modules on the first run)"
$null = Invoke-CoderCli -SessionToken $session -Arguments @('templates', 'push', $tpl, '--directory', "/templates/$($script:TemplateDir)",
    '--variables-file', '/tmp/template-vars.yaml', '--yes', '--message', "Start-Demo $(Get-Date -Format s)")
$desc = "Workspace for $repo - use it for tickets from the OpenProject project '$($op.project.name)'"
$null = Invoke-CoderCli -SessionToken $session -Arguments @('templates', 'edit', $tpl, '--display-name', $cfg.coder.templateDisplayName,
    '--description', $desc, '--icon', '/icon/code.svg', '--yes')
Write-Ok "Template '$tpl' active (its description guides the agent's template choice)"

# 7g) Template policies: runtime and template routing for Coder Agents
#     https://coder.com/docs/templates/managing-templates/schedule
#     https://coder.com/docs/coder-agents/platform-controls#template-routing
$null = Invoke-CoderCli -SessionToken $session -Arguments @('templates', 'edit', $tpl, '--agents-allowed=true',
    '--default-ttl', $cfg.coder.templateDefaultTtl, '--activity-bump', $cfg.coder.templateActivityBump, '--yes')
Write-Ok "Template '$tpl': autostop after $($cfg.coder.templateDefaultTtl), activity bump $($cfg.coder.templateActivityBump), allowed for agents"
if ($cfg.coder.restrictAgentsToDemoTemplate) {
    $others = Get-ListItems (Invoke-Json -Url "$coderUrl/api/v2/templates" -Headers $h) @('templates') | Where-Object { $_.name -ne $tpl }
    foreach ($t in $others) {
        $null = Invoke-CoderCli -SessionToken $session -Arguments @('templates', 'edit', $t.name, '--org', $t.organization_name, '--agents-allowed=false', '--yes')
        Write-Ok "Template '$($t.name)' blocked for Coder Agents (manual workspaces still possible)"
    }
}

Write-Step '8/8  Summary'
$firstTicket = Get-Value $runtime 'firstTicketId' '?'
if ($provider) { $modelInfo = "$($md.displayName) ($($md.id)) via $($pv.displayName)" } else { $modelInfo = 'NOT configured (run again with -AiApiKey)' }
$opProjectUrl = "$($urls.OpenProject)/projects/$($op.project.identifier)/work_packages"
$summary = @"
Coder Agents demo - local access
================================
Coder (Agents)   $coderUrl/agents
Coder (Admin)    $coderUrl/deployment/ai
OpenProject      $opProjectUrl
GitHub           https://github.com/$repo/pulls
AI model         $modelInfo

Login (Coder: e-mail, OpenProject: username)
  Coder          $($cfg.admin.email)
  OpenProject    admin
  Password       $adminPass

Demo prompt (Agents page):
  Work on OpenProject ticket #$firstTicket in project $($op.project.name) and open a pull request.
"@
Write-TextFile (Join-Path $script:StateDir 'access.txt') $summary

$mins = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
Write-Host ''
Write-Host "  Done in $mins minutes. Access details: .state\access.txt" -ForegroundColor Green
Write-Host ''
Write-Host $summary
Write-Host ''

if (-not $NoBrowser) {
    Start-Process $opProjectUrl
    Start-Process "$coderUrl/agents"
}
