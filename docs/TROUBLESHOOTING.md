# Troubleshooting

The commands below assume the default stack name `coder-agents-demo` and the default ports 7080 (Coder) and
8080 (OpenProject). If you changed `stack.name` or the ports in `demo.config.json`, adjust them accordingly.

## Quick diagnosis

```powershell
docker ps --filter label=com.docker.compose.project=coder-agents-demo
```

```powershell
docker logs --tail 80 coder-agents-demo-coder-1
```

Deployment health in Coder: http://localhost:7080/health ([docs](https://coder.com/docs/admin/monitoring/health-check)).

URLs and the admin login are in `.state/access.txt`.

## Docker engine

| Symptom | Cause / fix |
|---|---|
| Docker engine not reachable | Start your engine (Rancher Desktop, Docker Desktop or Docker Engine). With Rancher Desktop, *Preferences → Container Engine* must be **dockerd (moby)**, not containerd. Compose v2 (`docker compose`) is required. |
| `docker` talks to the wrong engine (several engines installed) | Run only one engine at a time, or set `docker.host` in `demo.config.json` (the scripts use it as `DOCKER_HOST`). Set the same `DOCKER_HOST` in your own terminal. |
| `Pool overlaps with other one on this address space` | `stack.networkSubnet` collides with an existing Docker network. Pick a free range in `demo.config.json`. |
| Port 7080/8080 already in use | Another service is using the port. Stop it, or set `stack.coderPort` / `stack.openProjectPort` in `demo.config.json` and run `Start-Demo.ps1` again. |
| OpenProject starts extremely slowly / containers die | Not enough RAM in the container VM → give the VM (Rancher Desktop *Virtual Machine*, Docker Desktop *Resources*) ≥ 8 GB. |
| Workspace build: `permission denied ... docker.sock` | Wrong socket group. Run `Start-Demo.ps1 -SkipBuild` again (it determines the group ID of the Docker socket and recreates the `coder` container). Check `docker.socketPath` in `demo.config.json`. |

## Coder / Coder Agents

| Symptom | Cause / fix |
|---|---|
| Agents page: no model to select | The AI provider is missing. Run `Start-Demo.ps1 -SkipBuild` (it prompts for the API key, or pass `-AiApiKey`). Check under *Admin settings → AI → Providers / Models*. |
| Agent is waiting ("queued") | Community license: at most 5 concurrently active agents. End/archive old chats (`Reset-Demo.ps1`). |
| Agent picks no template / the wrong template | The agent only reads the template's name, description and README. Check the description under *Templates → agent-workspace → Settings*; *Allow Coder Agents to create workspaces using this template* must be on. |
| Workspace hangs at "Connecting" | The workspace agent cannot reach Coder. `docker logs coder-<owner>-<workspace>`. The container must be attached to the network `coder-agents-demo` and reach `http://coder:7080`. |
| Template push fails (provider/module download) | Check internet/proxy – Coder downloads Terraform, providers and registry modules on the first push. |
| `git clone` in the startup script fails (401/404) | `GH_TOKEN` is missing or has no access to the (private) repository. Run `Start-Demo.ps1 -SkipBuild -GitHubToken <token>` (or with a working `gh auth token`), then restart the workspace (secrets are injected at start). |
| `gh pr create` fails (403) | A fine-grained PAT needs *Contents* and *Pull requests: Read & write* on the target repository. |
| No `openproject__*` tools in the chat, Coder log shows `not allowed by the destination policy` | Coder blocks MCP servers in private IP ranges (SSRF protection). `docker-compose.yml` allows only the demo network via `CODER_MCP_ALLOWED_PRIVATE_CIDRS` = `stack.networkSubnet`. If that subnet collides with another Docker network, change `stack.networkSubnet`, run `Stop-Demo.ps1 -Remove`, then `Start-Demo.ps1 -SkipBuild`. |
| No `openproject__*` tools in the chat | The MCP server is registered centrally: **Admin settings → AI → Coder Agents → MCP servers** → `openproject` must be active and `force_on`. `Start-Demo.ps1 -SkipBuild` recreates it or updates the token. Reachability from the Coder container: `docker exec coder-agents-demo-coder-1 wget -S -O /dev/null --post-data '{}' http://openproject/mcp` (401 = reachable). Then start a new chat. Fallback: `op-ticket show <ID>`. |
| Chat fails with `Anthropic returned an unexpected error ... tools.N.custom.input_schema: JSON schema is invalid` | `openproject.mcp.modelIntent` is `true`. Coder v2.40.0 then produces an invalid schema for MCP tools without parameters. Set it to `false` (default) or deny `list_statuses`, `current_user` and `list_types`, run `Start-Demo.ps1 -SkipBuild`, start a new chat. |
| A tool such as `create_work_package` is missing | Intended: it is on the MCP server's tool deny list (`openproject.mcp.toolDenyList` in `demo.config.json`). |
| Debug tab missing in the chat | `coder.chatDebugLogging` must be `true` in `demo.config.json` (sets `CODER_CHAT_DEBUG_LOGGING_ENABLED`); run `Start-Demo.ps1 -SkipBuild` to recreate the Coder container. |
| Chat cost / spend not shown | Cost display requires the AI Gateway entitlement (Premium). Token counts are in the debug tab. |
| `License requires telemetry but telemetry is disabled` | Trial/Premium licenses require telemetry. `coder.telemetry` in `demo.config.json` is therefore `true` by default (only disable it without a license). After a change, run `Start-Demo.ps1 -SkipBuild`, then add the license again: `coder licenses add -l <key>` or Deployment > Licenses. |
| "Audit Logs" only shows a license notice | Audit logs are a Premium feature ([docs](https://coder.com/docs/admin/security/audit-logs)). Community: server log (`docker logs coder-agents-demo-coder-1`), workspace build logs, chat history + debug export. |

Look inside a workspace manually:

```powershell
docker exec -it -u coder coder-<owner>-<workspace> bash
```

## OpenProject

| Symptom | Cause / fix |
|---|---|
| `Invalid host_name configuration` | Accessed with an unknown host name. Allowed are `localhost:8080` (`localhost:<openProjectPort>`) and `openproject`. |
| Status "In review" cannot be set | Run the seed again (`Start-Demo.ps1 -SkipBuild`); it creates the workflow transitions. |
| Admin password wrong | The seeded password only applies on the very first start of the OpenProject volume. If needed, `Stop-Demo.ps1 -Purge` and start again. |
| Seed aborts with `Couldn't find Role "Project admin"` or a missing type `Task` | OpenProject was initialized with a different default language (roles/types then have localized names). `docker-compose.yml` therefore pins `OPENPROJECT_DEFAULT__LANGUAGE` to `en`; `openproject.language` in `demo.config.json` only sets the UI language of the users. Fix: `docker rm -f coder-agents-demo-openproject-1`, `docker volume rm coder-agents-demo_openproject-pgdata coder-agents-demo_openproject-assets`, remove `openProjectAgentToken` from `.state/secrets.json`, then `Start-Demo.ps1 -SkipBuild`. Or simply start from scratch (below). |
| MCP returns 401 | The API token of the user `coder-agent` is invalid/expired → remove `openProjectAgentToken` from `.state/secrets.json` and run `Start-Demo.ps1 -SkipBuild` (creates a new token and updates the MCP server and the user secret). |

## Start from scratch

```powershell
.\scripts\Stop-Demo.ps1 -Purge
```

```powershell
.\scripts\Start-Demo.ps1
```
