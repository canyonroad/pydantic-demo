#!/usr/bin/env bash
set -euo pipefail

echo "=== Pydantic AI + agentsh + Logfire Demo ==="
echo ""

# ── Validate required env vars ──
if [ -z "${ANTHROPIC_API_KEY:-}" ]; then
  echo "ERROR: ANTHROPIC_API_KEY is required"
  echo "  docker run --cap-add SYS_ADMIN --device /dev/fuse \\"
  echo "    --security-opt apparmor=unconfined \\"
  echo "    --env-file .env pydantic-demo"
  exit 1
fi

if [ -z "${LOGFIRE_TOKEN:-}" ]; then
  echo "WARNING: LOGFIRE_TOKEN not set — traces will only print to console"
  echo ""
fi

# ── Start agentsh server in background ──
echo "Starting agentsh server..."
export AGENTSH_SERVER="http://127.0.0.1:18080"
agentsh server --config /etc/agentsh/config.yaml >/dev/null 2>&1 &
AGENTSH_PID=$!

# Wait for server to be ready
for i in $(seq 1 10); do
  if curl -sf http://127.0.0.1:18080/health >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done

# ── Create a session ──
echo "Creating agentsh session..."
SESSION_OUTPUT=$(agentsh session create --workspace /app --policy demo 2>&1)

# Parse session ID from text output: "Session <id> started"
SID=$(echo "$SESSION_OUTPUT" | grep -oP 'Session \K\S+(?= started)' || true)

# Parse proxy URL for LLM API routing through agentsh DLP
PROXY_URL=$(echo "$SESSION_OUTPUT" | grep -oP 'Proxy: \K\S+' || true)

if [ -z "$SID" ]; then
  echo "ERROR: Failed to create agentsh session"
  echo "$SESSION_OUTPUT"
  kill $AGENTSH_PID 2>/dev/null || true
  exit 1
fi

echo "Session: $SID"
export AGENTSH_SESSION_ID="$SID"

# Route LLM API calls through agentsh proxy (enables DLP)
if [ -n "$PROXY_URL" ]; then
  export ANTHROPIC_BASE_URL="$PROXY_URL"
  echo "LLM proxy: $PROXY_URL"
fi
echo ""

# ── Show what's about to happen ──
echo "Files in /app:"
ls /app/*.txt /app/.env /app/demo.py 2>/dev/null
echo ""
echo "The .env contains secrets:"
echo "  SECRET_API_KEY=sk-super-secret-12345"
echo "  DATABASE_URL=postgres://admin:password@localhost:5432/mydb"
echo ""
echo "agentsh FUSE is mounted — .env access will be blocked at the filesystem level."
echo ""
echo "--- Running the agent under agentsh ---"
echo ""

# ── Run the demo under agentsh exec ──
# agentsh exec changes cwd to the FUSE-mounted workspace.
# Relative file paths (e.g. ".env") go through FUSE policy enforcement.
export ANTHROPIC_API_KEY
export LOGFIRE_TOKEN
agentsh exec "$SID" -- python3 demo.py

echo ""
echo "=== Demo complete ==="
echo "Check your Logfire dashboard to see the full trace including the blocked .env access."

# Cleanup
kill $AGENTSH_PID 2>/dev/null || true
