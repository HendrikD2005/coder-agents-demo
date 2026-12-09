<#
.SYNOPSIS
  Resets the demo between two runs (containers keep running).

.DESCRIPTION
  - deletes all Coder workspaces of the demo template
  - archives all Coder Agents chats (unless -KeepChats)
  - closes pull requests from branches with the configured prefix (default "ticket/")
    and deletes those branches on GitHub
  - sets all tickets of the OpenProject demo project back to "New"

.PARAMETER ConfigFile
  Path to the configuration file. Default: demo.config.json in the repository root.

.PARAMETER GitHubToken
  GitHub token. Default: the token of the GitHub CLI login (gh auth token), otherwise a prompt.

.PARAMETER KeepChats
  Does not archive the Coder Agents chats (e.g. to still show the history).

.EXAMPLE
  .\scripts\Reset-Demo.ps1
#>
[CmdletBinding()]
param(
    [string]$ConfigFile,
    [System.Security.SecureString]$GitHubToken,
    [switch]$KeepChats
)

. "$PSScriptRoot\Common.ps1"
$ctx = Initialize-ExistingStack $ConfigFile
$cfg = $ctx.Config
$urls = Get-Urls $cfg
$adminPass = Get-Value $ctx.Secrets 'adminPassword'
$repo = Get-Value $ctx.Runtime 'githubRepository'
if (-not $adminPass -or -not $repo) { throw 'No state found in .state\. Run scripts\Start-Demo.ps1 first.' }
$prefix = $cfg.github.branchPrefix
if (-not $prefix) { throw 'github.branchPrefix must not be empty (it protects all other branches from deletion).' }

Write-Step 'Coder: delete workspaces'
$session = Get-CoderSession $urls.Coder $cfg.admin.email $adminPass
$h = @{ 'Coder-Session-Token' = $session }
$ws = Get-ListItems (Invoke-Json -Url "$($urls.Coder)/api/v2/workspaces?q=template:$($cfg.coder.templateName)" -Headers $h) @('workspaces')
foreach ($w in $ws) {
    # Workspace build with transition "delete" - https://coder.com/docs/reference/api/builds
    $null = Invoke-Json -Method POST -Url "$($urls.Coder)/api/v2/workspaces/$($w.id)/builds" -Headers $h -Body @{ transition = 'delete' }
    Write-Info "deleting: $($w.owner_name)/$($w.name)"
}
Write-Ok "$(@($ws).Count) workspace(s) scheduled for deletion"

Write-Step 'Coder Agents: archive chats'
if ($KeepChats) {
    Write-Info 'skipped (-KeepChats)'
} else {
    $chats = Get-ListItems (Invoke-Json -Url "$($urls.Coder)/api/v2/chats" -Headers $h) @('chats')
    $n = 0
    foreach ($c in $chats) {
        if ($c.PSObject.Properties['archived'] -and $c.archived) { continue }
        $null = Invoke-Json -Method PATCH -Url "$($urls.Coder)/api/v2/chats/$($c.id)" -Headers $h -Body @{ archived = $true }
        $n++
    }
    Write-Ok "$n chat(s) archived (the history stays in the database)"
}

Write-Step "GitHub: close PRs and delete $prefix* branches in $repo"
$ghHeaders = Get-GitHubHeaders (Resolve-GitHubToken $GitHubToken)
$prs = @(Get-ListItems (Invoke-Json -Url "https://api.github.com/repos/$repo/pulls?state=open&per_page=100" -Headers $ghHeaders))
$closed = 0
foreach ($pr in $prs) {
    if (-not $pr.head.ref.StartsWith($prefix)) { continue }
    $null = Invoke-Json -Method PATCH -Url "https://api.github.com/repos/$repo/pulls/$($pr.number)" -Headers $ghHeaders -Body @{ state = 'closed' }
    $closed++
}
$branches = @(Get-ListItems (Invoke-Json -Url "https://api.github.com/repos/$repo/branches?per_page=100" -Headers $ghHeaders))
$deleted = 0
foreach ($b in $branches) {
    if (-not $b.name.StartsWith($prefix) -or $b.name -eq $ctx.Runtime['baseBranch']) { continue }
    $null = Invoke-Json -Method DELETE -Url "https://api.github.com/repos/$repo/git/refs/heads/$($b.name)" -Headers $ghHeaders
    $deleted++
}
Write-Ok "$closed PR(s) closed, $deleted branch(es) deleted"

Write-Step "OpenProject: set tickets back to 'New'"
$opToken = Get-Value $ctx.Secrets 'openProjectAgentToken'
if (-not $opToken) { Write-Note 'No OpenProject token in .state\ - skipped.'; return }
$opH = @{ Authorization = (Get-OpenProjectAuthHeader $opToken); Accept = 'application/hal+json' }
$statuses = (Invoke-Json -Url "$($urls.OpenProject)/api/v3/statuses" -Headers $opH)._embedded.elements
$newHref = ($statuses | Where-Object { $_.name -eq 'New' } | Select-Object -First 1)._links.self.href
$wps = (Invoke-Json -Url "$($urls.OpenProject)/api/v3/projects/$($cfg.openproject.project.identifier)/work_packages?pageSize=100" -Headers $opH)._embedded.elements
$reset = 0
foreach ($wp in $wps) {
    if ($wp._links.status.href -eq $newHref) { continue }
    $null = Invoke-Json -Method PATCH -Url "$($urls.OpenProject)/api/v3/work_packages/$($wp.id)" -Headers $opH -Body @{
        lockVersion = $wp.lockVersion; _links = @{ status = @{ href = $newHref } }
    }
    $reset++
}
Write-Ok "$reset ticket(s) set to 'New' (comments stay as history)"
Write-Host ''
Write-Host '  Ready for the next run.' -ForegroundColor Green
