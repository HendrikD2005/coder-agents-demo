# Coder Agents demo: OpenProject ticket → AI agent → GitHub pull request

A local, self-contained demo environment that shows how an AI agent running in the
**[Coder](https://coder.com) control plane** (Coder Agents) reads an **OpenProject** ticket, implements it
in a Coder workspace with VS Code, opens a **pull request** on GitHub and reports back in the ticket.

```
OpenProject ticket ──(MCP tools openproject__*)──▶ Coder Agents (chat, control plane)
                                                         │ tool calls via the workspace agent
                                                         ▼
Comment + status "In review" ◀── Workspace (Docker, VS Code) ──▶ branch, tests, pull request on GitHub
```

| Component | Version / source |
|---|---|
| Coder | v2.40.0 (`ghcr.io/coder/coder`) + PostgreSQL 17, based on the [official compose.yaml](https://github.com/coder/coder/blob/main/compose.yaml) |
| Coder Agents | included; Community license allows up to 5 concurrently active agents ([docs](https://coder.com/docs/coder-agents)) |
| OpenProject | 18.0.1 (all-in-one image) with its MCP server at `/mcp` |
| Workspace | Docker template based on [examples/templates/docker](https://github.com/coder/coder/blob/main/examples/templates/docker/main.tf), code-server module 1.6.0 |
| AI model | configurable; default Anthropic `claude-haiku-5-5`. The key is stored only in the Coder control plane |
| Target repository | any GitHub repository you control; a small Node.js sample app is included |

## Prerequisites

- Docker engine with Compose v2 (Docker Desktop, Rancher Desktop with dockerd/moby, or Docker Engine), ≥ 8 GB RAM
- PowerShell 5.1 or 7 (Windows, macOS or Linux)
- [GitHub CLI](https://cli.github.com) signed in (`gh auth login`), or a fine-grained token with
  *Contents* and *Pull requests* (read & write) on the target repository
- An API key for the AI provider (default: Anthropic)

## Quick start

1. Create the target repository from the bundled sample app (or bring your own and adapt
   [openproject/tickets.json](openproject/tickets.json)):

   ```powershell
   .\scripts\New-SampleRepo.ps1 -Repository <owner>/<name>
   ```

2. Start everything (5–10 minutes on the first run). Set `github.repository` in
   [demo.config.json](demo.config.json) or pass it as a parameter:

   ```powershell
   .\scripts\Start-Demo.ps1 -GitHubRepository <owner>/<name>
   ```

   The script asks for the AI provider API key (hidden input) on the first run. URLs and the generated admin
   password are printed at the end and written to `.state/access.txt`.

3. Open **Coder → Agents** (http://localhost:7080/agents) and enter:

   > Work on OpenProject ticket #&lt;ID&gt; in project Coder Demo and open a pull request.

## Configuration and secrets

There is no `.env` file and nothing user-specific is hardcoded.

| What | Where |
|---|---|
| All non-secret settings (ports, versions, repository, model, policies, OpenProject names, MCP tool deny list) | [demo.config.json](demo.config.json) (committed; use `-ConfigFile` for a local copy such as `demo.config.local.json`, which is git-ignored) |
| Demo tickets | [openproject/tickets.json](openproject/tickets.json) |
| Agent system prompt and plan-mode instructions | [coder/agents/](coder/agents) |
| AI provider API key | `-AiApiKey` or interactive prompt → stored only in the Coder control plane |
| GitHub token | `-GitHubToken`, `gh auth token` or prompt → stored only as Coder user secret `GH_TOKEN` |
| Generated secrets (database password, OpenProject secret, admin password, OpenProject agent token) | `.state/` (git-ignored, created by `Start-Demo.ps1`) |

## Scripts

| Script | Purpose |
|---|---|
| `scripts\Start-Demo.ps1` | Start and configure everything (idempotent; `-SkipBuild`, `-NoBrowser`, `-AiApiKey` to replace the key) |
| `scripts\Reset-Demo.ps1` | Between two runs: delete workspaces, archive chats, close PRs and delete `ticket/*` branches, set tickets back to "New" |
| `scripts\Stop-Demo.ps1` | Stop; `-Remove` removes containers; `-Purge` deletes all local data |
| `scripts\New-SampleRepo.ps1` | Create a GitHub repository from `sample-app/` |

Run `Get-Help .\scripts\Start-Demo.ps1 -Detailed` for all parameters.

## Documentation

| Document | Content |
|---|---|
| [docs/DEMO-GUIDE.md](docs/DEMO-GUIDE.md) | Architecture, setup, demo script and answers on audit log, prompts/tool calls, policies, boundaries, network, users and the control plane, with links to the official Coder docs |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Common problems and fixes |

## Repository layout

```
demo.config.json                 all non-secret settings
docker-compose.yml               Coder + PostgreSQL + OpenProject (+ build profile for the workspace image)
coder/agents/                    system prompt and plan-mode instructions for Coder Agents
coder/templates/agent-workspace  Coder template (main.tf, AGENTS.md.tftpl, README)
workspace-image/                 Dockerfile (Java 21, Maven, Node 22, gh) + op-ticket (OpenProject REST fallback)
openproject/                     seed.rb (project, agent user, review status, tickets, API token) + tickets.json
sample-app/                      dependency-free Node.js todo API used as the default target repository
scripts/                         Start / Reset / Stop / New-SampleRepo (PowerShell 5.1 and 7)
docs/                            guide, troubleshooting, diagrams
```

## Security notes

This is a **local demo**: Coder and OpenProject run over plain HTTP on `localhost`, the Coder container has access to
the Docker socket, and the admin account has full rights. Do not expose it to a network as is. Use a fine-grained
GitHub token restricted to the demo repository.
