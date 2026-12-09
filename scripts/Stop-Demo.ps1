<#
.SYNOPSIS
  Stops the demo.

.PARAMETER ConfigFile
  Path to the configuration file. Default: demo.config.json in the repository root.

.PARAMETER Remove
  Removes the containers (data in the volumes is kept).

.PARAMETER Purge
  Deletes EVERYTHING local: containers, volumes (Coder database, OpenProject data), workspace
  containers/volumes and .state\. The GitHub repository is not touched.

.PARAMETER Force
  No confirmation prompt for -Purge.

.EXAMPLE
  .\scripts\Stop-Demo.ps1            # stop only

.EXAMPLE
  .\scripts\Stop-Demo.ps1 -Purge     # start over from scratch
#>
[CmdletBinding()]
param(
    [string]$ConfigFile,
    [switch]$Remove,
    [switch]$Purge,
    [switch]$Force
)

. "$PSScriptRoot\Common.ps1"
$ctx = Initialize-ExistingStack $ConfigFile
$stack = $ctx.Config.stack.name
if (-not (Test-DockerEngine)) { Write-Note 'Docker engine is not running - nothing to do.'; return }

# Workspace containers are created by Coder (Terraform), not by Compose -> find them by label and network
function Get-WorkspaceContainers {
    Invoke-Native $script:Docker @('ps', '-a', '--filter', 'label=coder.workspace_id', '--filter', "network=$stack", '--format', '{{.Names}}') | Where-Object { $_ }
}

if ($Purge) {
    if (-not $Force) {
        $answer = Read-Host 'Really delete ALL local demo data (Coder, OpenProject, workspaces, .state)? [y/N]'
        if ($answer -notin @('y', 'Y')) { Write-Info 'Cancelled.'; return }
    }
    Write-Step 'Remove workspace containers'
    $ws = @(Get-WorkspaceContainers)
    if ($ws.Count) { $null = Invoke-Native $script:Docker (@('rm', '-f') + $ws) }
    # Home volumes of all Coder workspaces on this engine (label set by the template)
    $vols = @(Invoke-Native $script:Docker @('volume', 'ls', '--filter', 'label=coder.workspace_id', '--format', '{{.Name}}') | Where-Object { $_ })
    if ($vols.Count) { $null = Invoke-Native $script:Docker (@('volume', 'rm', '-f') + $vols) }
    Write-Ok "$($ws.Count) container(s), $($vols.Count) volume(s)"

    Write-Step 'Remove compose stack including volumes'
    if ($ctx.Secrets.Count) {
        $null = Invoke-Compose @('--profile', 'build', 'down', '-v', '--remove-orphans')
    } else {
        Write-Note 'No .state\ found - removing containers and volumes by project label.'
        $ids = @(Invoke-Native $script:Docker @('ps', '-aq', '--filter', "label=com.docker.compose.project=$stack") | Where-Object { $_ })
        if ($ids.Count) { $null = Invoke-Native $script:Docker (@('rm', '-f') + $ids) }
        $pv = @(Invoke-Native $script:Docker @('volume', 'ls', '-q', '--filter', "label=com.docker.compose.project=$stack") | Where-Object { $_ })
        if ($pv.Count) { $null = Invoke-Native $script:Docker (@('volume', 'rm', '-f') + $pv) }
    }
    Remove-Item $script:StateDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Ok 'Everything deleted. Start again with .\scripts\Start-Demo.ps1'
    return
}

if (-not $ctx.Secrets.Count) { Write-Note 'No .state\ found - the demo has not been started from this folder.'; return }

Write-Step 'Stop workspaces'
$ws = @(Get-WorkspaceContainers)
if ($ws.Count) { $null = Invoke-Native $script:Docker (@('stop') + $ws) -AllowFail }
Write-Ok "$($ws.Count) workspace container(s) stopped"

if ($Remove) {
    Write-Step 'Remove containers (data is kept)'
    $null = Invoke-Compose @('down', '--remove-orphans')
} else {
    Write-Step 'Stop containers'
    $null = Invoke-Compose @('stop')
}
Write-Ok 'Demo stopped. Start again with .\scripts\Start-Demo.ps1 -SkipBuild'
