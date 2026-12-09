# Demo guide: OpenProject ticket → Coder Agents → pull request

This guide describes the demo architecture, the setup, the demo script for the presenter, and answers the typical
technical questions (audit, prompts, tool calls, policies, boundaries, network, users, control plane).
All statements about Coder are based on the **official Coder documentation** (Coder **v2.40.0**, released
December 1, 2026). Every section links its source under `coder.com/docs/...`; the same pages are available as
Markdown under `github.com/coder/coder/tree/main/docs`. Features that require a **Premium license** are marked as such.

Troubleshooting: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

---

## 1. What the demo shows and why

### 1.1 The flow

1. **OpenProject** holds a ticket (e.g. "Add a health endpoint") in the project **Coder Demo**.
2. On the **Agents** page in Coder, the presenter enters a prompt:
   *"Work on OpenProject ticket #<ID> in project Coder Demo and open a pull request."*
3. **Coder Agents** (the agent loop in the Coder control plane) reads the ticket through the **OpenProject MCP tools**,
   picks the template **agent-workspace** based on the template description, and provisions a workspace
   (Docker container with Java 21, Maven, Node 22, GitHub CLI, jq, VS Code in the browser; repository already cloned).
4. The agent changes the code, runs the tests, creates a branch `ticket/<ID>-<slug>`, commits with the prefix `OP#<ID>:`,
   pushes, and opens the pull request against the configured target repository with `gh pr create`.
5. The agent comments on the ticket (PR link) and sets the status to **In review**.
6. The presenter opens **VS Code** in the workspace, shows the diff and the tests, and then the PR on GitHub.

Every tool call (read a file, run a command, MCP tool) appears live in the chat timeline.

### 1.2 Why Coder Agents instead of an "agent inside the workspace"

Coder deprecated and removed **Coder Tasks** (an agent inside the workspace, e.g. Claude Code via AgentAPI) in v2.34;
the supported path is **Coder Agents**: the agent loop runs in the control plane, LLM credentials never leave the
control plane, and the workspace is "plain" infrastructure without any AI software.
Sources: [Migrate from the Tasks API to the Chats API](https://coder.com/docs/coder-agents/tasks-to-chats-migration),
[Coder Agents](https://coder.com/docs/coder-agents), [Architecture](https://coder.com/docs/coder-agents/architecture).

That is the stronger message for the demo: **"The workspace knows nothing about AI. Keys, prompts, chat history and
policies are central – the agent uses the same connection as the developer's IDE."**

License: Community and Premium licenses allow **up to 5 concurrently active agents**, with no runtime limit;
additional agents wait in a queue. Source: [Licensing & usage](https://coder.com/docs/coder-agents/licensing-usage).

### 1.3 Containers: one for Coder, or more?

The [official `compose.yaml`](https://github.com/coder/coder/blob/main/compose.yaml) consists of **two** containers:
`coder` (control plane) and `database` (PostgreSQL ≥ 13). Coder needs PostgreSQL; according to the docs the
"built-in database" variant (`docker run … ghcr.io/coder/coder`) is meant for proofs of concept only, and an external
PostgreSQL is recommended ([Install Coder via Docker](https://coder.com/docs/install/server/docker)). The demo therefore uses:

| Container | Image | Purpose |
|---|---|---|
| `coder` | `ghcr.io/coder/coder:v2.40.0` | Dashboard, API, provisioner (Terraform), Coder Agents, built-in DERP relay |
| `database` | `postgres:17` | Coder's database (users, templates, chats, audit) |
| `openproject` | `openproject/openproject:18.0.1` | OpenProject all-in-one, including its own PostgreSQL and MCP server (`/mcp`) |
| `coder-<owner>-<workspace>` | `coder-agents-demo/workspace:latest` | **Workspaces** – created by Coder itself through the Docker socket, one container + home volume per workspace |

All of them are attached to the Docker network `coder-agents-demo` (`stack.name` in `demo.config.json`); workspaces
reach the control plane at `http://coder:7080`.

![Architecture: from ticket to pull request with Coder](architecture.svg)

---

## 2. Setup

### 2.1 Prerequisites

* A **Docker engine with Compose v2** (`docker compose`): Rancher Desktop (container engine **dockerd (moby)**),
  Docker Desktop, or any Docker Engine. The container VM needs **≥ 8 GB RAM**.
* **PowerShell** 5.1 or 7.
* **GitHub CLI** `gh`, signed in (`gh auth status`) – recommended. Alternatively a fine-grained PAT for the target
  repository (*Contents* and *Pull requests*: Read & write), passed as `-GitHubToken` or entered at the prompt.
* An **API key for the AI provider** (default: Anthropic). It is entered only into the Coder control plane
  (Admin settings → AI → Providers).
* Internet access for image downloads, Terraform providers/registry modules, GitHub and the AI provider.

### 2.2 Step 1: Create the target repository

The agent opens pull requests against a GitHub repository you control. The quickest option is the bundled
`sample-app/` (a small zero-dependency Node.js 22 todo REST API, tests via `node --test`):

```powershell
.\scripts\New-SampleRepo.ps1 -Repository <owner>/<name> -Visibility private
```

This creates the repository with `gh` and pushes `sample-app/` to the branch `main`.

You can also bring your own repository. In that case adjust the demo tickets in `openproject/tickets.json` so they
match your code; the default tickets target the sample app (health endpoint, reject empty todo titles (bug), filter
todos by done state, document the API in the README).

### 2.3 Step 2: Configure `demo.config.json`

`demo.config.json` holds all non-secret settings and is committed; it must never contain secrets. At minimum set
`github.repository`:

| Section | Key settings |
|---|---|
| `stack` | Compose project/network name (`coder-agents-demo`), ports (`coderPort` 7080, `openProjectPort` 8080), network subnet (`networkSubnet`, also the only private range Coder may reach MCP servers in), workspace image |
| `versions` | Coder, OpenProject, PostgreSQL |
| `docker` | optional `host` (if several engines are installed), socket path, minimum memory |
| `admin` | Coder admin username (`admin`) and email (`admin@example.com`) |
| `github` | `repository` (`owner/name`), `baseBranch` (`main`), `branchPrefix` (`ticket/`) |
| `ai` | provider, model (`claude-haiku-5-5`, "Claude Haiku 5.5"), response language |
| `coder` | template name, telemetry, chat debug logging, lifecycle values (agent workspace TTL, chat retention days, template default TTL / activity bump), whether agents are restricted to the demo template |
| `openproject` | language, project (`coder-demo` / "Coder Demo"), agent user (`coder-agent`), review status ("In review"), tickets file, MCP tool deny list |

Instead of editing the file you can pass the repository directly with `-GitHubRepository <owner>/<name>`.

### 2.4 Step 3: Run `Start-Demo.ps1`

```powershell
.\scripts\Start-Demo.ps1 -GitHubRepository <owner>/<name>
```

There is no `.env` file. Secrets are passed as parameters or entered at an interactive prompt and are stored only
inside Coder:

* `-AiApiKey` (SecureString): prompted if the AI provider does not exist in Coder yet; stored in the control plane.
* `-GitHubToken` (SecureString): falls back to `gh auth token`, then to a prompt; stored as a Coder user secret.
* `-AdminPassword` (SecureString): otherwise a random password is generated.
* `-GitHubOAuthClientId` / `-GitHubOAuthClientSecret`: optional External Auth (see 2.6).
* `-ConfigFile` (alternative config file), `-BaseBranch`, `-SkipBuild` (do not rebuild the workspace image),
  `-NoBrowser` (do not open the browser).

Generated infrastructure secrets (PostgreSQL password, OpenProject `SECRET_KEY_BASE`, admin password, agent token)
live in the git-ignored `.state/` folder. URLs and the admin login are written to `.state/access.txt`.

The script is idempotent and performs the following steps, each with the documented method:

| Step | What happens | Docs |
|---|---|---|
| Docker | Check the engine, determine the group ID of the Docker socket (`group_add`) | [Install via Docker](https://coder.com/docs/install/server/docker) |
| Image | Build `coder-agents-demo/workspace` (base `codercom/example-base:ubuntu` from the official Docker template) | [examples/templates/docker](https://github.com/coder/coder/blob/main/examples/templates/docker/main.tf) |
| Compose | Start `database`, `coder`, `openproject` | [compose.yaml](https://github.com/coder/coder/blob/main/compose.yaml) |
| OpenProject | Project **Coder Demo**, user **Coder Agent**, tickets from `openproject/tickets.json`, status **In review** + workflows, API token (via `rails runner`) | OpenProject [MCP Server](https://github.com/opf/openproject/blob/dev/docs/system-admin-guide/ai/mcp-server/README.md) |
| Coder: admin | First user (role **Owner**) via `POST /api/v2/users/first` | [Users](https://coder.com/docs/admin/users) |
| Coder: LLM | Provider (deployment-wide) + model (per organization, default) via `/api/v2/ai/providers`, `/api/v2/organizations/{org}/chats/models` | [Getting started](https://coder.com/docs/coder-agents/getting-started), [Models](https://coder.com/docs/coder-agents/models) |
| Coder: policy | Deployment-wide **system prompt** (branch/PR rules, feedback to the ticket, reply in the configured language) from `coder/agents/system-prompt.md` via `PUT /api/v2/chats/config/system-prompt` | [Platform controls → System prompt](https://coder.com/docs/coder-agents/platform-controls#system-prompt) |
| Coder: policy | **Plan mode instructions** (mandatory sections of a plan: ticket + acceptance criteria, files, tests, branch, risks) from `coder/agents/plan-mode-instructions.md` via `PUT /api/v2/chats/config/plan-mode-instructions` | [Plan mode instructions](https://coder.com/docs/coder-agents/platform-controls#plan-mode-instructions) |
| Coder: policy | **Lifecycle**: autostop fallback (default 1 h) for agent workspaces without a template autostop (`PUT …/chats/config/workspace-ttl`), delete archived chats after N days (default 7, `PUT …/chats/config/retention-days`) | [Workspace autostop fallback](https://coder.com/docs/coder-agents/platform-controls#workspace-autostop-fallback), [Data retention](https://coder.com/docs/coder-agents/platform-controls/chat-retention) |
| Coder: policy | **OpenProject MCP, central** per organization (`POST/PATCH /api/v2/organizations/{org}/mcp-servers`): `force_on`, auth `api_key` (token only in the control plane), `model_intent` (from `openproject.mcp.modelIntent`, off by default, see 5.3), `allow_in_plan_mode`, **tool deny list** from `openproject.mcp.toolDenyList` (default `create_work_package`, `delete_work_package_relation`, `create_time_entry`, `update_time_entry`, `delete_time_entry`) | [MCP servers](https://coder.com/docs/coder-agents/platform-controls/mcp-servers) |
| Coder: secrets | GitHub token as a **user secret** → environment variable `GH_TOKEN` in all of the admin's workspaces (`coder secret create … --env GH_TOKEN`); the OpenProject token likewise as a user secret | [User secrets](https://coder.com/docs/workspaces/user-secrets) |
| Coder: template | `coder templates push agent-workspace --variables-file …`, then display name/description/icon via `coder templates edit` | [Creating templates](https://coder.com/docs/templates/creating-templates) |
| Coder: policy | Template `agent-workspace`: `--default-ttl 2h --activity-bump 30m --agents-allowed=true` (values from `demo.config.json`); **all other templates** (e.g. `basic`) `--agents-allowed=false` – manual workspaces from them remain possible | [Workspace scheduling](https://coder.com/docs/templates/managing-templates/schedule), [Template routing](https://coder.com/docs/coder-agents/platform-controls#template-routing) |

The same settings can also be shown manually in the dashboard – the UI paths are listed in section 5.

### 2.5 What is in the template (`coder/templates/agent-workspace/main.tf`)

* `coder_agent.main` with **`dir`** set to the cloned repository: the agent starts inside the repo
  ([Set a meaningful working directory](https://coder.com/docs/coder-agents/platform-controls/template-optimization#set-a-meaningful-working-directory)).
* `startup_script`: GitHub access (`gh auth setup-git` with `GH_TOKEN` **or** the token from Coder External Auth), `git clone`,
  `~/.coder/AGENTS.md` (rendered with repository, base branch and OpenProject values: points the agent to the repository's own
  `AGENTS.md`/`README.md` for build and test commands, git workflow – it is added to the system prompt of every chat,
  [Add workspace context with AGENTS.md](https://coder.com/docs/coder-agents/getting-started#add-workspace-context-with-agentsmd)).
  The OpenProject MCP server is **not** configured in the workspace: it is registered **centrally** in the control plane
  (see 2.4); otherwise the `openproject__*` tools would appear twice and without the deny list.
* The OpenProject token is still available in the workspace as `OPENPROJECT_API_TOKEN` – only for the REST fallback
  `op-ticket`. To show the agent with no token in the workspace at all, remove the secret and the fallback.
* **VS Code as the default app**: module `registry.coder.com/coder/code-server/coder` 1.6.0 with `order = 1` and `folder` = repo
  ([code-server](https://registry.coder.com/modules/coder/code-server)); **VS Code Desktop** is a default app of every
  workspace anyway ([Visual Studio Code](https://coder.com/docs/workspaces/workspace-access/vscode)).
* External apps **OpenProject** and **Pull Requests** (`coder_app` with `external = true`) as shortcuts in the workspace.
* Docker container on the network `coder-agents-demo`, home volume, labels – as in the official Docker template.
* `README.md` and the template description name the language, stack, repository and OpenProject project: **this is how
  the agent chooses the template** ([Optimize your templates](https://coder.com/docs/coder-agents/getting-started#optimize-your-templates)).

### 2.6 Optional: GitHub External Auth (Git tab in the chat)

With your own GitHub OAuth app (callback `http://localhost:7080/external-auth/primary-github/callback`, adjust the port
if you changed `stack.coderPort`) and `-GitHubOAuthClientId` / `-GitHubOAuthClientSecret`, Coder sets
`CODER_EXTERNAL_AUTH_0_*` and shows the **Git** tab with diff and PR status in the chat. Sources:
[External authentication](https://coder.com/docs/admin/external-auth),
[Git providers](https://coder.com/docs/coder-agents/platform-controls/git-providers). Without an OAuth app the demo works
through the user secret `GH_TOKEN`; then show the diff and PR in VS Code or on GitHub.

---

## 3. Start, reset, stop

| Situation | Command |
|---|---|
| Start of the day (engine running, images already built) | `.\scripts\Start-Demo.ps1 -SkipBuild` |
| Between two runs (delete agent workspaces, archive chats, close PRs from `ticket/` branches and delete those branches, set tickets back to "New") | `.\scripts\Reset-Demo.ps1` (add `-KeepChats` to keep old chats for showing) |
| End of the day | `.\scripts\Stop-Demo.ps1` (`-Remove` also removes the containers; data stays in the volumes) |
| Start from scratch | `.\scripts\Stop-Demo.ps1 -Purge` (`-Force` skips the confirmation), then `.\scripts\Start-Demo.ps1` |

After the start, URLs and the admin login are in `.state/access.txt`. Before a live demo, **do one complete dry run so
that as much as possible works offline**: images are local, Terraform providers/modules are cached in the Coder
container after the first `templates push`. GitHub and the AI provider still need internet access.

---

## 4. Demo script (about 8 minutes)

| Min. | Screen | What to do / say |
|---|---|---|
| 0:00 | OpenProject, work packages | Open the ticket, show the acceptance criteria. "This is the task. No developer is working on it." |
| 0:45 | Coder → **Agents** | Show the model dropdown (approved by the admin). Send the prompt: *"Work on OpenProject ticket #<ID> in project Coder Demo and open a pull request."* |
| 1:00 | Chat timeline | Comment on the tool calls: `openproject__search_work_packages` (read the ticket), `list_templates`/`create_workspace` (template choice based on the description), then file/shell tools in the workspace. "Every step runs with **my** identity and my permissions." |
| 2:30 | Workspaces → open the workspace | Open **VS Code** (browser app): repository, changes live. Terminal tab: tests running. |
| 5:00 | Chat → right panel **Debug** | Expand a step: request to the provider, response, token usage. "This is traceability at request level – exportable as JSON." |
| 6:00 | GitHub → Pull requests | Show the PR with description and test evidence; branch `ticket/<ID>-…`, **not** the base branch. |
| 6:30 | OpenProject → ticket | Comment by **Coder Agent** with PR link, status **In review**. |
| 7:00 | Coder → **Admin settings → AI** | Providers (key only here), Models, **Coder Agents → Instructions** (system prompt + plan mode instructions), **Templates** (`basic` blocked for agents), **MCP servers** (OpenProject `force_on`, 5 tools blocked by the deny list, token redacted), **Lifecycle** (autostop fallback 1 h, retention 7 days). "Policy is platform configuration, not a request to the model." |
| 8:00 | Wrap-up | Answer questions using section 5 (audit, boundaries, licensing). |

**Fallbacks**

* The agent does not find the MCP tools → **Admin settings → AI → Coder Agents → MCP servers**: is the server `openproject`
  active and `force_on`? Then start a new chat. Alternatively the agent can use `op-ticket show <ID>` (REST) – this is
  described in `AGENTS.md`.
* The agent is stuck in the queue ("queued") → Community limit of 5 active agents; `Reset-Demo.ps1` archives old chats.
* Internet/LLM unavailable → show a prepared chat (kept with `-KeepChats`) and the finished PR from an earlier run.
* Pre-fill the prompt: `http://localhost:7080/agents?prompt=<URL-encoded text>` only fills the input field, it does not send
  ([Link to a new chat with a prompt](https://coder.com/docs/coder-agents/getting-started#link-to-a-new-chat-with-a-prompt)).

---

## 5. Technical Q&A

### 5.1 Where is the audit log?

* **Audit logs** are a **Premium feature**. They record user operations (among others workspaces, templates, users,
  API keys, licenses, and since Coder Agents also `Chat`, `ChatModelConfig`, `ChatInstructionSettings`,
  `ChatOrganizationSystemPrompt`, `ChatProject`, `MCPServerConfig`, `AIProvider`, `AIProviderKey`, `Skill`). Visible to the roles
  **Auditor** and **Owner** in the dashboard; also via REST API (`get-audit-logs`) and as `audit_log` service log lines
  (JSON with `CODER_LOG_JSON`) that can be forwarded to Splunk and similar tools; retention via `CODER_AUDIT_LOGS_RETENTION`.
  Source: [Audit logs](https://coder.com/docs/admin/security/audit-logs).
* **Connection logs** (who connected to which workspace when, via SSH/IDE/app/port forwarding) are also Premium.
  Source: [Connection logs](https://coder.com/docs/admin/monitoring/connection-logs).
* **In the Community edition** (this demo) show instead: the server log (`docker logs coder-agents-demo-coder-1`),
  workspace build logs in the dashboard, the complete **chat history in the database** (survives deleting the workspace) and the
  **debug export** of a chat as JSON.
* Adding a license: `coder licenses add -l <key>` ([Licensing](https://coder.com/docs/install/prepare/licensing)).
  Requirement: telemetry on (`CODER_TELEMETRY_ENABLE=true`, the demo default via `coder.telemetry`); otherwise Coder reports
  "License requires telemetry". Check the status under Deployment > Licenses or with `coder licenses list`; with a license
  (including a trial) audit logs, groups, custom roles etc. are unlocked.

### 5.2 Where can I see prompts, inputs/outputs and timings?

* **Chat timeline (Agents page):** every prompt, every model response, every tool call with arguments and result.
  The history is stored in the Coder database, not in the workspace. Sources: [Tools](https://coder.com/docs/coder-agents/tools),
  [Chat persistence](https://coder.com/docs/coder-agents#chat-persistence).
* **Debug tab** (enabled deployment-wide in the demo via `CODER_CHAT_DEBUG_LOGGING_ENABLED=true`, `coder.chatDebugLogging`):
  per chat turn the normalized request to the LLM provider, the complete response, token usage, retries, errors and policy
  metadata; **Export debug logs** downloads everything as JSON; API `GET /api/experimental/chats/{chat}/debug/runs`. Without
  the deployment override, the admin controls under **Admin settings → AI → Coder Agents → Lifecycle** ("Let users record chat
  debug logs") whether users may enable it themselves.
  Source: [Chat debug logging](https://coder.com/docs/coder-agents/platform-controls/chat-debug-logging).
* **Summary tab / overview card** of a chat: cost (only with the AI Gateway entitlement, Premium), uncommitted changes per repo,
  pull requests, subagents, attachments. Source: [Chat overview](https://coder.com/docs/coder-agents#chat-overview).
* **Timings:** Coder records **Agent Time** (duration of the model calls) for license accounting; a duration per agent loop
  with the number of tool calls is shown in the **AI Gateway sessions** (Premium): prompt, initiator, tokens (input/output/cache),
  network requests, duration, cost. Sources: [Licensing & usage → Agent Time](https://coder.com/docs/coder-agents/licensing-usage),
  [Audit AI sessions](https://coder.com/docs/ai-governance/ai-gateway/audit).
* **Sharing chats:** read access for users/groups via the share icon; can be disabled deployment-wide with
  `CODER_DISABLE_CHAT_SHARING`. Source: [Chat sharing](https://coder.com/docs/coder-agents/chat-sharing).

### 5.3 Where can I see tool calls?

* In the **chat timeline**: "Tool calls and their results are visible in the chat timeline, so you can always inspect what the
  agent did and why." Built-in tools (`list_templates`, `read_template`, `create_workspace`, file/shell tools) run with the
  **RBAC identity of the chat owner**; MCP tools are named `<server>__<tool>` (here `openproject__search_work_packages` etc.).
  Sources: [Tools](https://coder.com/docs/coder-agents/tools), [Workspace MCP tools](https://coder.com/docs/coder-agents/extending-agents#workspace-mcp-tools).
* For centrally registered MCP servers the admin can enforce **`model_intent`**: the model must justify every tool call in plain
  text, shown as a status label. Source: [MCP servers](https://coder.com/docs/coder-agents/platform-controls/mcp-servers).
  In this demo it is **off by default** (`openproject.mcp.modelIntent`): with Coder v2.40.0 and Anthropic, enabling it makes
  every chat fail with `tools.N.custom.input_schema: JSON schema is invalid`, because OpenProject tools without parameters
  (`list_statuses`, `current_user`, `list_types`) get `"properties": null`. To show it anyway, enable it and add those three
  tools to `openproject.mcp.toolDenyList`.
* Premium: the **AI Gateway** logs tool calls including arguments and MCP server URL per session, also for agents outside of
  Coder Agents (Claude Code, Cursor, Codex …). Source: [Audit AI sessions](https://coder.com/docs/ai-governance/ai-gateway/audit).

### 5.4 Where can I see an agent's policies, and how do I restrict them?

Principle from the docs: *"All agent configuration is admin-level … Enforcement, not defaults."* Everything is under
**Admin settings → AI** ([Platform controls](https://coder.com/docs/coder-agents/platform-controls)):

| Policy | Where | Edition |
|---|---|---|
| Allowed **providers** (API keys, base URL/proxy) | AI → **Providers** (deployment-wide) | all |
| Allowed **models**, default model, context limit, thinking budget, model permissions | AI → **Models** (per organization) | all |
| **System prompt** (deployment-wide) + organization instructions, **plan mode instructions** | AI → Coder Agents → **Instructions** | all |
| **Template routing**: which templates agents may use (toggle per template; `coder templates edit --agents-allowed=false`) | AI → Coder Agents → **Templates** or template settings | all |
| **MCP servers**: auth, `force_on`/`default_on`/`default_off`, tool allow/deny lists, `model_intent`, ACL per group | AI → Coder Agents → **MCP servers** | all (ACL in all editions) |
| **Autostop fallback** for agent workspaces, **debug logging**, **retention** of archived chats | AI → Coder Agents → **Lifecycle** | all |
| **Who may use Coder Agents**: remove the role **Coder Agents User** (`agents-access`) from the default roles and assign it selectively | Admin settings → Organizations → Roles / Members | Premium |
| **Budgets** (spend per user/group and month), Spend page | AI → **Spend**, group settings | Premium (AI Gateway) |
| **Turn/payload limits** (`CODER_CHAT_MAX_STEPS_PER_TURN` …), **chat sharing** off (`CODER_DISABLE_CHAT_SHARING`) | Server flags/env | all |
| **Lifecycle hooks**: external policy service that observes or denies agent events (experiment `agent-lifecycle-hooks`) | `CODER_EXPERIMENTS`, `CODER_CHAT_HOOK_*` | experimental |

Sources: [Platform controls](https://coder.com/docs/coder-agents/platform-controls), [Models](https://coder.com/docs/coder-agents/models),
[MCP servers](https://coder.com/docs/coder-agents/platform-controls/mcp-servers), [Control who can use Coder Agents](https://coder.com/docs/coder-agents/getting-started#control-who-can-use-coder-agents),
[Spend management](https://coder.com/docs/coder-agents/platform-controls/spend-management), [Chat lifecycle hooks](https://coder.com/docs/admin/setup/chat-lifecycle-hooks).

**Show in the demo:** Instructions (system prompt with branch/PR rules), the Templates toggles, Lifecycle (debug logging), and in
the workspace `~/.coder/AGENTS.md` as the repo-specific addition. Important to mention: the docs themselves stress that
security-critical boundaries (network, push targets) should **not** depend on the system prompt but be enforced at the
infrastructure level ([Infrastructure-level enforcement](https://coder.com/docs/coder-agents/platform-controls#infrastructure-level-enforcement)) → 5.5.

### 5.5 Where can I see agent boundaries?

* **"Agent Boundaries" is now called "Agent Firewall"** (Premium, part of AI Governance): a process-based firewall that enforces
  allowed domains and HTTP verbs for terminal-based agents (Claude Code, Codex, custom agents), logs blocked requests in the
  workspace and streams audit logs to the control plane (column **Network** in the AI Gateway sessions). Configured as `config.yaml` /
  Terraform module `registry.coder.com/coder/agent-firewall/coder` with an `allowlist`. **Note from the docs:** Agent Firewall will be
  phased out in favor of more comprehensive sandboxing. Sources: [Agent Firewall](https://coder.com/docs/ai-governance/agent-firewall),
  [AI Governance](https://coder.com/docs/ai-governance).
* **With Coder Agents the boundary is the workspace:** the agent loop runs in the control plane, the workspace needs **no** access
  to the LLM provider – only to the control plane and the Git provider. Everything else can be blocked at the network level
  ([Configure network boundaries](https://coder.com/docs/coder-agents/platform-controls/template-optimization#configure-network-boundaries)).
* **Sandboxing building blocks** according to the docs: kernel isolation (gVisor, Kata, VMs), network isolation (NetworkPolicy, egress proxy,
  OpenShell, Cilium), secrets isolation (API key scopes, AI Gateway, service accounts), fast startup (prebuilds). Ready-made registry
  templates (`coder-labs/kubernetes-agent-sandbox`, `kubernetes-sandboxed`, `kubernetes-openshell`); the sandbox profile as an
  **immutable parameter** (`mutable = false`) so that neither the user nor the agent can loosen the boundary later.
  Sources: [Sandbox agents](https://coder.com/docs/templates/extending-templates/sandbox-agents),
  [Network isolation](https://coder.com/docs/coder-agents/platform-controls/agent-isolation) (example with two pods + NetworkPolicy).
* **In the demo:** the boundary is the Docker container on the network `coder-agents-demo`; the workspace contains no LLM key. Be honest:
  in this local Docker demo outbound traffic is not restricted; in Kubernetes/production you add NetworkPolicy/an egress proxy.

### 5.6 Network access, agent policies, workspace permissions

**Network** ([Networking](https://coder.com/docs/admin/networking)):

* Three node types: users, control plane, workspaces. Only the control plane needs an **inbound** address (`CODER_ACCESS_URL`,
  HTTP/HTTPS with WebSockets). Workspaces dial **outbound** to the control plane; the workspace needs **no inbound ports**
  ([No inbound ports](https://coder.com/docs/coder-agents/architecture#no-inbound-ports)).
* User ↔ workspace: end-to-end encrypted (WireGuard/Tailscale fork); direct connection via **STUN** (`CODER_DERP_SERVER_STUN_ADDRESSES`,
  can be disabled for air-gapped setups), otherwise relayed through the control plane's built-in **DERP**. Browser connections are always relayed.
* Web apps/port forwarding through the dashboard need `CODER_WILDCARD_ACCESS_URL`; the **browser-only connections** option hides SSH/VS Code Desktop.
  Sources: [Configure control plane access](https://coder.com/docs/admin/setup), [Port forwarding](https://coder.com/docs/admin/networking/port-forwarding).
* Egress restrictions for agent workspaces: see 5.5 (template/infrastructure, not a Coder setting).

**Agent policies:** see 5.4 (everything under Admin settings → AI).

**Workspace permissions** ([Groups and roles](https://coder.com/docs/admin/users/groups-roles)):

| Role (deployment-wide) | May |
|---|---|
| **Member** | own workspaces (via the org default role *Organization Workspace Access*) |
| **Template Admin** | manage all templates, see all workspaces, external provisioners |
| **User Admin** | create/suspend users, groups (Premium) |
| **Auditor** | read audit logs (Premium) |
| **Owner** | everything – including SSH/terminal into other users' workspaces; can be disabled with `CODER_DISABLE_OWNER_WORKSPACE_ACCESS` |

Organization roles: *Organization Admin*, *Organization User Admin*, *Organization Template Admin*, *Organization Auditor*,
*Organization Workspace Access*, *Organization Workspace Creation Ban* (forbids creating workspaces, overrides other roles),
*Coder Agents User*. **Template permissions** (who may *Use*/*Admin* a template, removing the *Everyone* group) are Premium
([Template permissions](https://coder.com/docs/templates/template-permissions)); **quotas** (budget per group) are Premium
([Quotas](https://coder.com/docs/admin/users/quotas)). Coder Agents: *"Your permissions apply"* – the agent can only use templates
and workspaces that the user may use ([Tools](https://coder.com/docs/coder-agents/tools)).

### 5.7 Creating and restricting users

* **Create:** dashboard **Users → New user** (username, email, password, roles) or CLI `coder users create`. Password login is the
  default; for production use SSO via **OIDC** (Okta, Keycloak, Entra ID …) or **GitHub** with MFA at the IdP; groups/roles via
  **IdP sync**. Sources: [Users](https://coder.com/docs/admin/users), [OIDC](https://coder.com/docs/admin/users/oidc-auth),
  [GitHub](https://coder.com/docs/admin/users/github-auth), [IdP sync](https://coder.com/docs/admin/users/idp-sync).
* **Restrict:**
  * Role **Member** without additional roles = own workspaces only; *Organization Workspace Creation Ban* forbids workspaces entirely.
  * **Coder Agents** for a pilot group only: remove `agents-access` from the default roles and assign it selectively (Premium).
  * **Suspend:** Users → ⋮ → **Suspend** or `coder users suspend <user>`; **reactivate** the same way; **reset password** via ⋮ → Reset password
    or `coder reset-password`. Suspended and *dormant* users do not count as license seats.
  * Premium: **groups** control template access, **custom roles** at organization level (e.g. "Compliance Auditor": read audit logs, no
    workspaces), **organizations** to separate teams. Sources: [Groups and roles](https://coder.com/docs/admin/users/groups-roles),
    [Organizations](https://coder.com/docs/admin/users/organizations).
  * Per-user secrets: **user secrets** (`coder secret create … --env/--file`) end up only in that user's workspaces
    ([User secrets](https://coder.com/docs/workspaces/user-secrets)).
* **Demo tip:** create a second user `guest`, sign in and show: they only see their own workspaces, but (Community default) also have
  Coder Agents with the models approved by the admin – policies apply to everyone.

### 5.8 Where can I see the control plane?

* The control plane **is** the `coder` container (`coderd`): dashboard, REST API, provisioner, Coder Agents loop and DERP relay in
  one binary. Managed through **Admin settings** (top menu): deployment settings, **AI** (Providers, Models, Coder Agents,
  Spend), **Organizations**, licenses (`coder licenses add`), users.
* **Deployment health:** `http://localhost:7080/health` (access URL check, database, DERP, websocket, provisioner daemons) and as
  JSON via the API. Source: [Deployment health](https://coder.com/docs/admin/monitoring/health-check).
* **Configuration** happens through environment variables/flags (`coder server --help`), e.g. `CODER_ACCESS_URL`, `CODER_PG_CONNECTION_URL`,
  `CODER_HTTP_ADDRESS`, `CODER_EXPERIMENTS`. Sources: [Configure control plane access](https://coder.com/docs/admin/setup),
  [Configuration reference](https://coder.com/docs/admin/setup/configuration-reference).
* **Observability:** Prometheus metrics, logs, health check, notifications (Slack/Teams/email). Source:
  [Monitoring](https://coder.com/docs/admin/monitoring).
* Architecture diagram (components without detail text): [`architecture.svg`](architecture.svg), shown in section 1.3.
* Three paths to the model (Coder Agents, chat in local VS Code, terminal agent in the workspace):

  ![Three paths to the model: where Coder observes and what it secures](flows.svg)

* To explain it: control plane in the middle, arrows to LLM providers (only from the control plane) and to workspaces
  (through the same tunnel as terminal/IDE). Source: [Architecture](https://coder.com/docs/coder-agents/architecture).

---

## 6. Community vs. Premium – what the demo shows and what needs a license

| Topic | Community (this demo) | Premium / AI Premium |
|---|---|---|
| Coder Agents | yes, up to 5 concurrently active agents | AI Premium: unlimited concurrency, Agent Hours |
| Chat timeline, tool calls, debug tab/export, chat persistence, chat sharing, projects | yes | yes |
| Providers/models, system prompt, template routing, MCP servers (incl. ACL), lifecycle, retention | yes | yes |
| Cost per chat, Spend page, budgets | – | AI Gateway |
| AI Gateway (sessions with prompts, tokens, tool calls, reasoning; central keys; central MCP servers) | – | yes |
| Agent Firewall (formerly Agent Boundaries) | – | yes (being replaced by sandboxing) |
| Audit logs, connection logs | – | yes |
| Groups, custom roles, organizations (editing default roles), template permissions, quotas | – | yes |
| Create/suspend users, roles Owner/User Admin/Template Admin/Auditor/Member, OIDC/GitHub login, user secrets | yes | yes |

Sources: [Licensing & usage](https://coder.com/docs/coder-agents/licensing-usage), [AI Governance](https://coder.com/docs/ai-governance),
[Audit logs](https://coder.com/docs/admin/security/audit-logs), [Groups and roles](https://coder.com/docs/admin/users/groups-roles),
[Template permissions](https://coder.com/docs/templates/template-permissions), [Feature stages](https://coder.com/docs/reference/feature-stages).

---

## 7. Sources (official Coder documentation, v2.40)

* Coder Agents: [Overview](https://coder.com/docs/coder-agents) · [Getting started](https://coder.com/docs/coder-agents/getting-started) ·
  [Architecture](https://coder.com/docs/coder-agents/architecture) · [Tools](https://coder.com/docs/coder-agents/tools) ·
  [Models](https://coder.com/docs/coder-agents/models) · [Extending agents](https://coder.com/docs/coder-agents/extending-agents) ·
  [Bring your own MCP servers](https://coder.com/docs/coder-agents/bring-your-own-mcp-servers) · [Projects](https://coder.com/docs/coder-agents/projects) ·
  [Chat sharing](https://coder.com/docs/coder-agents/chat-sharing) · [Licensing & usage](https://coder.com/docs/coder-agents/licensing-usage) ·
  [Tasks → Chats migration](https://coder.com/docs/coder-agents/tasks-to-chats-migration)
* Platform controls: [Overview](https://coder.com/docs/coder-agents/platform-controls) · [Template optimization](https://coder.com/docs/coder-agents/platform-controls/template-optimization) ·
  [MCP servers](https://coder.com/docs/coder-agents/platform-controls/mcp-servers) · [Chat debug logging](https://coder.com/docs/coder-agents/platform-controls/chat-debug-logging) ·
  [Spend management](https://coder.com/docs/coder-agents/platform-controls/spend-management) · [Git providers](https://coder.com/docs/coder-agents/platform-controls/git-providers) ·
  [Network isolation](https://coder.com/docs/coder-agents/platform-controls/agent-isolation)
* AI Governance (Premium): [Overview](https://coder.com/docs/ai-governance) · [AI Gateway](https://coder.com/docs/ai-governance/ai-gateway) ·
  [Audit AI sessions](https://coder.com/docs/ai-governance/ai-gateway/audit) · [Agent Firewall](https://coder.com/docs/ai-governance/agent-firewall)
* Templates: [Docker example](https://github.com/coder/coder/blob/main/examples/templates/docker/main.tf) · [Sandbox agents](https://coder.com/docs/templates/extending-templates/sandbox-agents) ·
  [Template permissions](https://coder.com/docs/templates/template-permissions) · [code-server module](https://registry.coder.com/modules/coder/code-server)
* Administration: [Install via Docker](https://coder.com/docs/install/server/docker) · [compose.yaml](https://github.com/coder/coder/blob/main/compose.yaml) ·
  [Control plane access](https://coder.com/docs/admin/setup) · [Networking](https://coder.com/docs/admin/networking) · [External auth](https://coder.com/docs/admin/external-auth) ·
  [Users](https://coder.com/docs/admin/users) · [Groups and roles](https://coder.com/docs/admin/users/groups-roles) · [Organizations](https://coder.com/docs/admin/users/organizations) ·
  [Audit logs](https://coder.com/docs/admin/security/audit-logs) · [Connection logs](https://coder.com/docs/admin/monitoring/connection-logs) ·
  [Deployment health](https://coder.com/docs/admin/monitoring/health-check) · [User secrets](https://coder.com/docs/workspaces/user-secrets) ·
  [VS Code](https://coder.com/docs/workspaces/workspace-access/vscode) · [Licensing](https://coder.com/docs/install/prepare/licensing)
* OpenProject: [MCP Server](https://github.com/opf/openproject/blob/dev/docs/system-admin-guide/ai/mcp-server/README.md) (endpoint `/mcp`, API token or OAuth with scope `mcp`)
