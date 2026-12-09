# Coder template "agent-workspace"
#
# Derived from the official Docker template
#   https://github.com/coder/coder/blob/main/examples/templates/docker/main.tf
# plus the recommendations for agent templates (working directory, AGENTS.md):
#   https://coder.com/docs/coder-agents/platform-controls/template-optimization
#   https://coder.com/docs/coder-agents/extending-agents
#
# The workspace contains NO AI software and NO LLM keys: the agent loop runs in the Coder control
# plane (Coder Agents) and uses the workspace agent for file and shell access.
#
# Secrets are not template variables. GH_TOKEN and OPENPROJECT_API_TOKEN are Coder user secrets
# (https://coder.com/docs/workspaces/user-secrets) created by scripts/Start-Demo.ps1.

terraform {
  required_providers {
    coder = {
      source  = "coder/coder"
      version = "~> 2.20"
    }
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 4.7"
    }
  }
}

# Template variables are set by scripts/Start-Demo.ps1 from demo.config.json
variable "workspace_image" {
  type        = string
  description = "Docker image of the workspace (built from workspace-image/)"
}
variable "docker_network" {
  type        = string
  description = "Docker network of the compose stack; Coder is reachable there as http://coder:7080"
}
variable "coder_internal_url" {
  type    = string
  default = "http://coder:7080"
}
variable "github_repo" {
  type        = string
  description = "owner/name of the repository the agent works on"
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repo))
    error_message = "github_repo must have the form owner/name."
  }
}
variable "base_branch" {
  type    = string
  default = "main"
}
variable "branch_prefix" {
  type    = string
  default = "ticket/"
}
variable "openproject_url" {
  type        = string
  default     = "http://openproject"
  description = "OpenProject URL inside the Docker network"
}
variable "openproject_public_url" {
  type        = string
  description = "OpenProject URL as seen from the browser"
}
variable "openproject_project" {
  type        = string
  description = "Identifier of the OpenProject project"
}
variable "review_status" {
  type    = string
  default = "In review"
}
variable "response_language" {
  type    = string
  default = "English"
}

locals {
  repo_name = element(split("/", var.github_repo), 1)
  repo_dir  = "/home/coder/${local.repo_name}"
  agents_md = templatefile("${path.module}/AGENTS.md.tftpl", {
    github_repo            = var.github_repo
    repo_dir               = local.repo_dir
    base_branch            = var.base_branch
    branch_prefix          = var.branch_prefix
    openproject_project    = var.openproject_project
    openproject_public_url = var.openproject_public_url
    review_status          = var.review_status
    response_language      = var.response_language
  })
}

data "coder_provisioner" "me" {}
data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

resource "coder_agent" "main" {
  arch = data.coder_provisioner.me.arch
  os   = "linux"
  dir = local.repo_dir

  env = {
    GIT_AUTHOR_NAME        = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL       = data.coder_workspace_owner.me.email
    GIT_COMMITTER_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL    = data.coder_workspace_owner.me.email
    GITHUB_REPO            = var.github_repo
    GITHUB_BASE_BRANCH     = var.base_branch
    OPENPROJECT_URL        = var.openproject_url
    OPENPROJECT_PUBLIC_URL = var.openproject_public_url
    OPENPROJECT_PROJECT    = var.openproject_project
    GH_PROMPT_DISABLED     = "1"
    GH_NO_UPDATE_NOTIFIER  = "1"
  }

  startup_script = <<-EOT
    set -eu
    REPO_DIR="${local.repo_dir}"

    # Option A (default): GH_TOKEN is a Coder user secret, injected into every shell and startup script
    #   https://coder.com/docs/workspaces/user-secrets
    # Option B: Coder External Auth (GitHub OAuth app)
    #   https://coder.com/docs/admin/external-auth
    if [ -z "$${GH_TOKEN:-}" ] && coder external-auth access-token primary-github >/tmp/gh-token 2>/dev/null; then
      gh auth login --with-token </tmp/gh-token >/dev/null 2>&1 || true
      rm -f /tmp/gh-token
    fi
    gh auth setup-git >/dev/null 2>&1 || true

    if [ ! -d "$REPO_DIR/.git" ]; then
      git clone --branch "${var.base_branch}" "https://github.com/${var.github_repo}.git" "$REPO_DIR"
    fi

    # AGENTS.md in the scan root ~/.coder is added to the system prompt of every chat
    mkdir -p "$HOME/.coder"
    echo '${base64encode(local.agents_md)}' | base64 -d > "$HOME/.coder/AGENTS.md"

    if [ -f "$REPO_DIR/pom.xml" ]; then
      nohup sh -c "cd '$REPO_DIR' && mvn -B -q dependency:go-offline" >/tmp/deps-warmup.log 2>&1 &
    elif [ -f "$REPO_DIR/package-lock.json" ]; then
      nohup sh -c "cd '$REPO_DIR' && npm ci --ignore-scripts" >/tmp/deps-warmup.log 2>&1 &
    fi
  EOT

  metadata {
    display_name = "CPU"
    key          = "0_cpu_usage"
    script       = "coder stat cpu"
    interval     = 10
    timeout      = 1
  }
  metadata {
    display_name = "RAM"
    key          = "1_ram_usage"
    script       = "coder stat mem"
    interval     = 10
    timeout      = 1
  }
  metadata {
    display_name = "Home Disk"
    key          = "3_home_disk"
    script       = "coder stat disk --path $${HOME}"
    interval     = 60
    timeout      = 1
  }
}

# VS Code in the browser; VS Code Desktop is a built-in Coder app
module "code-server" {
  count    = data.coder_workspace.me.start_count
  source   = "registry.coder.com/coder/code-server/coder"
  version  = "1.6.0"
  agent_id = coder_agent.main.id
  folder   = local.repo_dir
  order    = 1
  settings = {
    "workbench.startupEditor" = "none"
    "files.autoSave"          = "afterDelay"
  }
}

resource "coder_app" "openproject" {
  agent_id     = coder_agent.main.id
  slug         = "openproject"
  display_name = "OpenProject"
  url          = "${var.openproject_public_url}/projects/${var.openproject_project}/work_packages"
  icon         = "/emojis/1f4cb.png"
  external     = true
  order        = 10
}

resource "coder_app" "github" {
  agent_id     = coder_agent.main.id
  slug         = "github"
  display_name = "Pull Requests"
  url          = "https://github.com/${var.github_repo}/pulls"
  icon         = "/icon/github.svg"
  external     = true
  order        = 11
}

resource "docker_volume" "home_volume" {
  name = "coder-${data.coder_workspace.me.id}-home"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.owner_id"
    value = data.coder_workspace_owner.me.id
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
  labels {
    label = "coder.workspace_name_at_creation"
    value = data.coder_workspace.me.name
  }
}

resource "docker_container" "workspace" {
  count    = data.coder_workspace.me.start_count
  image    = var.workspace_image
  name     = "coder-${data.coder_workspace_owner.me.name}-${lower(data.coder_workspace.me.name)}"
  hostname = data.coder_workspace.me.name
  # The agent reaches Coder inside the compose network instead of via localhost
  entrypoint = ["sh", "-c", replace(coder_agent.main.init_script, "/http:\\/\\/(localhost|127\\.0\\.0\\.1):[0-9]+/", var.coder_internal_url)]
  env        = ["CODER_AGENT_TOKEN=${coder_agent.main.token}", "CODER_AGENT_URL=${var.coder_internal_url}"]
  networks_advanced {
    name = var.docker_network
  }
  volumes {
    container_path = "/home/coder"
    volume_name    = docker_volume.home_volume.name
    read_only      = false
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.owner_id"
    value = data.coder_workspace_owner.me.id
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
  labels {
    label = "coder.workspace_name"
    value = data.coder_workspace.me.name
  }
}
