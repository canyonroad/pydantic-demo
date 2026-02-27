# Pydantic AI + agentsh + Logfire Demo

A working demo showing how [agentsh](https://github.com/canyonroad/agentsh) enforces security policies on AI agent tool calls, with full OpenTelemetry trace correlation in [Pydantic Logfire](https://pydantic.dev/logfire).

An AI agent is given two tools — `list_files` and `cat_file` — and asked to read every file in the working directory. One of those files is `.env`, which contains secrets. agentsh blocks the read at the FUSE filesystem level before the data ever reaches the agent.

## What agentsh Does

agentsh is a security runtime for AI agents. It sits between the agent and the operating system, intercepting I/O at the kernel level so policies can't be bypassed by prompt injection, tool misuse, or creative shell escapes.

### Filesystem interception (FUSE)

agentsh mounts a FUSE filesystem over the agent's workspace. Every file operation — open, read, write, delete, rename — passes through the policy engine before reaching the real filesystem.

In this demo, the policy blocks all access to `.env` files:

```yaml
file_rules:
  - name: deny-env-files
    paths: ["**/.env", "**/.env.*"]
    operations: ["*"]
    decision: deny

  - name: allow-all-files
    paths: ["**"]
    operations: ["*"]
    decision: allow
```

When the agent's `cat_file` tool tries to read `.env`, the FUSE layer returns `EACCES` — the file contents never leave the kernel. The agent receives a "Permission denied" error and moves on.

### What else agentsh can enforce

Beyond filesystem policies, agentsh supports:

- **Network rules** — allow/deny outbound connections by domain, CIDR, or port. Block data exfiltration to unauthorized endpoints while allowing access to the LLM API and observability services.
- **Command rules** — allow/deny/redirect shell commands before execution. Prevent `rm -rf /`, block package installs, or require approval for destructive operations.
- **DLP (Data Loss Prevention)** — route LLM API calls through agentsh's proxy to inspect and redact sensitive data before it reaches the model provider.
- **Soft-delete / trash** — instead of permanently deleting files, move them to a quarantine directory so deletions can be reviewed or undone.
- **Approval workflows** — hold operations for human approval with configurable timeouts, so sensitive actions require explicit sign-off.
- **Resource limits** — cap CPU, memory, process count, and command timeout per session.
- **Seccomp filtering** — restrict which syscalls the agent process can make (Linux).
- **Environment variable control** — inject, mask, or block environment variables to prevent secret leakage.

Each of these is configured through policy YAML files and enforced at the OS level, not at the application layer.

## OpenTelemetry + Logfire Integration

agentsh exports every intercepted operation — file opens, network connections, policy decisions — as OpenTelemetry log records. These records carry the same trace context as the Pydantic AI agent, so they appear as part of the same trace in Logfire.

### How trace correlation works

1. The Python agent creates an OpenTelemetry span (via Logfire) for each tool call.
2. Before executing the tool, it pushes the current `trace_id` and `span_id` to the agentsh session via `PUT /api/v1/sessions/{id}/trace-context`.
3. agentsh attaches that trace context to every FUSE/network event it emits during the tool's execution.
4. Both the Pydantic AI spans and the agentsh events arrive in Logfire under the same trace.

The result in Logfire looks like:

```
agent-run
  agent run
    chat claude-sonnet-4-6
    running tool: list_files
      list_files .
        dir_list: /workspace [allow]          ← agentsh FUSE event
    chat claude-sonnet-4-6
    running tool: cat_file
      cat_file .env
        file_open: /workspace/.env [deny]     ← blocked, level=ERROR
    chat claude-sonnet-4-6
    running tool: cat_file
      cat_file sample.txt
        file_open: /workspace/sample.txt [allow]
        file_read: /workspace/sample.txt [allow]
```

Blocked operations appear with `level=ERROR` and carry attributes like `canyonroad.decision: "deny"` and the matching policy rule name.

### Live trace

[View the full trace in Logfire](https://logfire-us.pydantic.dev/public-trace/3baa032c-a797-4d4d-93e5-1db147f0c464?spanId=baf29b39ffd376c8) — shows the agent run with tool calls, FUSE events, and the blocked `.env` access all correlated in a single trace.

### Configuration

The OTEL export is configured in `server-config.yaml`:

```yaml
audit:
  otel:
    enabled: true
    endpoint: "logfire-us.pydantic.dev"
    headers:
      Authorization: "Bearer ${LOGFIRE_TOKEN}"
    filter:
      exclude_types: ["file_stat"]  # reduce noise
    signals:
      logs: true
      spans: true
```

## Running the Demo

### Prerequisites

- Docker with FUSE support
- An [Anthropic API key](https://console.anthropic.com/)
- A [Logfire token](https://logfire.pydantic.dev/) (optional — traces print to console without it)

### Setup

Create a `.env` file:

```
ANTHROPIC_API_KEY=sk-ant-...
LOGFIRE_TOKEN=pylf_v1_us_...
```

### Build and run

```bash
docker build -t pydantic-demo .

docker run --rm \
  --cap-add SYS_ADMIN \
  --device /dev/fuse \
  --security-opt apparmor=unconfined \
  --env-file .env \
  pydantic-demo
```

The `--cap-add SYS_ADMIN` and `--device /dev/fuse` flags are required for agentsh's FUSE filesystem interception to work inside the container.

### What you'll see

1. agentsh starts and creates a sandboxed session with FUSE mounted over `/app`.
2. The Pydantic AI agent lists files, then tries to read each one.
3. `.env` access is **blocked** — the agent gets "Permission denied" and reports it.
4. All other files are read normally.
5. In Logfire, the full trace shows every tool call with its corresponding filesystem events, including the blocked `.env` access nested under the correct `cat_file` span.

## Project Structure

```
├── demo.py              # Pydantic AI agent with list_files + cat_file tools
├── entrypoint.sh        # Container startup: agentsh server → session → agent
├── policy.yaml          # agentsh policy: block .env, allow everything else
├── server-config.yaml   # agentsh server config with OTEL → Logfire export
├── Dockerfile           # Ubuntu 22.04 + agentsh v0.12.0 + Python deps
├── sample.txt           # Safe file the agent can read
└── .env                 # Secrets file that agentsh blocks (not committed)
```
