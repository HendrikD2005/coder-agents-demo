<#
.SYNOPSIS
  Creates the demo target repository on GitHub from the bundled sample-app\ folder.

.DESCRIPTION
  Copies sample-app\ into a temporary folder, creates an initial commit and uses the GitHub CLI
  to create the repository and push it. Requires "gh auth login" beforehand.
  The script refuses to touch an existing repository.

.PARAMETER Repository
  Repository to create (owner/name), e.g. my-org/todo-api.

.PARAMETER Visibility
  private (default) or public.

.PARAMETER ConfigFile
  Path to the configuration file (used for the branch name github.baseBranch).

.EXAMPLE
  .\scripts\New-SampleRepo.ps1 -Repository my-org/todo-api
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')] [string]$Repository,
    [ValidateSet('private', 'public')] [string]$Visibility = 'private',
    [string]$ConfigFile
)

. "$PSScriptRoot\Common.ps1"
$cfg = Read-DemoConfig $ConfigFile
$branch = $cfg.github.baseBranch

$gh = Get-Command gh -ErrorAction SilentlyContinue
$git = Get-Command git -ErrorAction SilentlyContinue
if (-not $gh -or -not $git) { throw 'This script needs git and the GitHub CLI (gh). See https://cli.github.com' }
$null = Invoke-Native $gh.Source @('auth', 'status')

$null = Invoke-Native $gh.Source @('repo', 'view', $Repository, '--json', 'name') -AllowFail
if ($LASTEXITCODE -eq 0) { throw "Repository $Repository already exists. Use it directly with -GitHubRepository or pick another name." }

$source = Join-Path $script:Root 'sample-app'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("coder-demo-sample-" + (New-RandomHex 4))
Write-Step "Prepare $Repository from sample-app\"
Copy-Item -Path $source -Destination $work -Recurse
try {
    $null = Invoke-Native $git.Source @('-C', $work, 'init', '-b', $branch)
    $null = Invoke-Native $git.Source @('-C', $work, 'add', '-A')
    $null = Invoke-Native $git.Source @('-C', $work, 'commit', '-m', 'Initial commit: todo API sample')
    Write-Step "Create GitHub repository ($Visibility) and push branch $branch"
    $null = Invoke-Native $gh.Source @('repo', 'create', $Repository, "--$Visibility", '--source', $work, '--remote', 'origin', '--push',
        '--description', 'Target repository for the Coder Agents demo')
    Write-Ok "https://github.com/$Repository"
} finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "  Next: set github.repository to `"$Repository`" in demo.config.json or run" -ForegroundColor Green
Write-Host "  .\scripts\Start-Demo.ps1 -GitHubRepository $Repository" -ForegroundColor Green
