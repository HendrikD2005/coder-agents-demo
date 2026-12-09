# Workspace image for the Coder template "agent-workspace".
# Base: the official Coder example image (Ubuntu, user "coder" with sudo) used by the Docker template
#   https://github.com/coder/coder/blob/main/examples/templates/docker/main.tf
# Toolchain for the bundled sample app: Node.js 22, GitHub CLI, jq.
FROM codercom/example-base:ubuntu

USER root

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates curl git jq less unzip \
 && mkdir -p -m 755 /etc/apt/keyrings \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

COPY --from=node:22-bookworm-slim /usr/local/bin/node /usr/local/bin/node
COPY --from=node:22-bookworm-slim /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -sf /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -sf /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# OpenProject helper (REST fallback in case the MCP server is unavailable)
COPY op-ticket /usr/local/bin/op-ticket
RUN sed -i 's/\r$//' /usr/local/bin/op-ticket && chmod 755 /usr/local/bin/op-ticket \
 && node --version && gh --version

USER coder
WORKDIR /home/coder
