# Workspace image for the Coder template "agent-workspace".
# Base: the official Coder example image (Ubuntu, user "coder" with sudo) used by the Docker template
#   https://github.com/coder/coder/blob/main/examples/templates/docker/main.tf
# Toolchain: Java 21, Maven, Node.js 22, GitHub CLI, jq. Add whatever your target repository needs.
FROM codercom/example-base:ubuntu

ARG MAVEN_VERSION=3.9.9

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

# Java 21 (Eclipse Temurin, Ubuntu based -> glibc compatible)
COPY --from=eclipse-temurin:21-jdk /opt/java/openjdk /opt/java/openjdk
ENV JAVA_HOME=/opt/java/openjdk
ENV PATH=$JAVA_HOME/bin:$PATH

RUN curl -fsSL "https://archive.apache.org/dist/maven/maven-3/${MAVEN_VERSION}/binaries/apache-maven-${MAVEN_VERSION}-bin.tar.gz" \
      | tar -xz -C /opt \
 && ln -s "/opt/apache-maven-${MAVEN_VERSION}" /opt/maven
ENV MAVEN_HOME=/opt/maven
ENV PATH=/opt/maven/bin:$PATH

COPY --from=node:22-bookworm-slim /usr/local/bin/node /usr/local/bin/node
COPY --from=node:22-bookworm-slim /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -sf /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -sf /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# OpenProject helper (REST fallback in case the MCP server is unavailable)
COPY op-ticket /usr/local/bin/op-ticket
RUN sed -i 's/\r$//' /usr/local/bin/op-ticket && chmod 755 /usr/local/bin/op-ticket \
 && java -version && mvn -version && node --version && gh --version

USER coder
WORKDIR /home/coder
