# The agent behind /review (.github/workflows/review.yml, started by run.sh). It holds Claude Code
# and what it takes to download, unpack and search source code: no compilers and no runtimes.
FROM debian:13-slim

# moved by hand, so that a review does not change with a release
ARG CLAUDE_VERSION=2.1.358

RUN apt-get update \
 && apt-get install -y --no-install-recommends bash bzip2 ca-certificates curl diffutils file git jq patch ripgrep unzip xz-utils zstd \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 10001 --create-home reviewer \
 && install -d -o reviewer /work

USER reviewer
RUN curl -fsSL https://claude.ai/install.sh | bash -s -- "$CLAUDE_VERSION" \
 && /home/reviewer/.local/bin/claude --version

COPY system-prompt.md schema.json mcp.json agent.sh /opt/review/

# The last two are for Hetzner's API: no beta fields it does not know, and no line at the start of the
# system prompt that changes between requests, as that would defeat its automatic prompt cache.
ENV PATH=/home/reviewer/.local/bin:/usr/local/bin:/usr/bin:/bin \
    DISABLE_AUTOUPDATER=1 \
    CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 \
    CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
    CLAUDE_CODE_ATTRIBUTION_HEADER=0

WORKDIR /review
ENTRYPOINT ["bash", "/opt/review/agent.sh"]
