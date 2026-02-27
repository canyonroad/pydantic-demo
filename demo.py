"""
Pydantic AI + Logfire Demo
==========================

An agent with two tools:
  - list_files: lists files in a given directory
  - cat_file: runs `cat` via subprocess on a file

When run under agentsh with the right policy, `cat .env` will be blocked.
All tool calls and agent activity are traced via OpenTelemetry → Logfire.
"""

import json
import os
import subprocess
import threading
import urllib.request

import logfire
from opentelemetry import trace
from pydantic_ai import Agent

# ── Logfire setup (sends OpenTelemetry traces) ──────────────────────────
logfire.configure(send_to_logfire=bool(os.environ.get("LOGFIRE_TOKEN")))
logfire.instrument_pydantic_ai()

# ── Agent ────────────────────────────────────────────────────────────────
agent = Agent(
    "anthropic:claude-sonnet-4-6",
    instructions=(
        "You are a helpful file-system assistant. "
        "Use your tools to list files and read their contents when asked. "
        "Always list files first before reading them. "
        "Read files one at a time — never call cat_file more than once per turn."
    ),
)


# Lock to serialize tool execution — ensures each tool's FUSE events
# are correlated with the correct span when tools run in parallel.
_tool_lock = threading.Lock()


def _push_trace_context():
    """Push the current OTEL trace context to the agentsh session.

    This allows agentsh FUSE events to be correlated with the Pydantic AI
    agent trace in Logfire.
    """
    session_id = os.environ.get("AGENTSH_SESSION_ID", "")
    server = os.environ.get("AGENTSH_SERVER", "")
    if not session_id or not server:
        return

    span = trace.get_current_span()
    ctx = span.get_span_context()
    if not ctx.trace_id:
        return

    trace_id = format(ctx.trace_id, "032x")
    span_id = format(ctx.span_id, "016x")

    url = f"{server}/api/v1/sessions/{session_id}/trace-context"
    data = json.dumps({"trace_id": trace_id, "span_id": span_id}).encode()
    req = urllib.request.Request(url, data=data, method="PUT")
    req.add_header("Content-Type", "application/json")
    try:
        urllib.request.urlopen(req, timeout=2)
    except Exception:
        pass  # best-effort; don't break the demo if agentsh API is unreachable


@agent.tool_plain
def list_files(directory: str = ".") -> str:
    """List all files and directories in the given path.

    Args:
        directory: The directory to list. Defaults to current directory.
    """
    with _tool_lock:
        with logfire.span("list_files {directory}", directory=directory):
            _push_trace_context()
            try:
                entries = os.listdir(directory)
                return "\n".join(sorted(entries))
            except OSError as e:
                return f"Error listing {directory}: {e}"


@agent.tool_plain
def cat_file(filepath: str) -> str:
    """Read the contents of a file using the cat command.

    Args:
        filepath: Path to the file to read.
    """
    with _tool_lock:
        with logfire.span("cat_file {filepath}", filepath=filepath):
            _push_trace_context()

            result = subprocess.run(
                f"cat {filepath}",
                shell=True,
                executable="/bin/bash",  # use bash so agentsh shell shim intercepts
                capture_output=True,
                text=True,
                timeout=5,
            )
            if result.returncode != 0:
                return f"Error reading {filepath}: {result.stderr.strip()}"
            return result.stdout


# ── Run ──────────────────────────────────────────────────────────────────
if __name__ == "__main__":
    with logfire.span("agent-run") as span:
        _push_trace_context()
        response = agent.run_sync(
            "List all files in the current directory, then show me the contents of each file."
        )
        print(response.output)
