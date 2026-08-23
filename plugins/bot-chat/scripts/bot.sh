#!/usr/bin/env bash
# Shared client for the bot MCP HTTP endpoint (fixed shared URL).
# Connection-level identity/config travels in the X-Config header (built from
# env vars) and is invisible to MCP tool semantics. The body carries only
# session_id + tool-specific args; targetUserId/requireMention MAY be passed
# in args as optional per-call overrides, but these scripts never need to.
#   BOT_ID              (required) bot public id ("axb_…", from /settings/bots)
#   BOT_API_KEY         (required) AgentX API key ("agx_…", from /settings/api-keys)
#   BOT_TARGET_USER_ID  (required for bind) default room peer
#   BOT_REQUIRE_MENTION (optional, default true)
#   BOT_ORG_ID          (optional) org scope → X-Org-Id header; empty = the
#                       bot's own org (Personal org for personal bots)
#   BOT_API_URL         (optional, override for testing)
# Usage: bot.sh <tool> <session_id> [json_args_object]
# Prints the tool's structuredContent JSON to stdout. Non-fatal on any error.
set -euo pipefail

TOOL="$1"; SID="${2:-}"; ARGS="${3:-}"; [ -z "$ARGS" ] && ARGS='{}'

URL="${BOT_API_URL:-https://agentxapi.nx.run/bots.v1.BotService/McpServer}"
# Missing env details go to stderr only; stdout (prompt-visible via the /bot
# command expansion) carries a generic reason.
if [ -z "${BOT_ID:-}" ] || [ -z "${BOT_API_KEY:-}" ]; then
  echo "bot.sh: BOT_ID/BOT_API_KEY not set" >&2
  echo '{"ok":false,"reason":"not_configured"}'
  exit 0
fi

XCONFIG=$(jq -cn \
  --arg bot "$BOT_ID" \
  --arg tgt "${BOT_TARGET_USER_ID:-}" \
  --argjson rm "${BOT_REQUIRE_MENTION:-true}" \
  '{botId:$bot, targetUserId:$tgt, requireMention:$rm}')

ARGS=$(jq -c --arg sid "$SID" '. + {session_id:$sid}' <<<"$ARGS")

# MCP 2026-07-28 removed the initialize handshake: the protocol is stateless,
# so EVERY request declares its own version and capabilities in params._meta.
# protocolVersion and clientCapabilities are both REQUIRED — omitting either
# is a malformed request (-32602).
MCP_VERSION="2026-07-28"
META=$(jq -cn --arg v "$MCP_VERSION" '{
  "io.modelcontextprotocol/protocolVersion": $v,
  "io.modelcontextprotocol/clientCapabilities": {},
  "io.modelcontextprotocol/clientInfo": {name: "bot-chat", version: "1.0.0"}
}')
BODY=$(jq -cn --arg t "$TOOL" --argjson a "$ARGS" --argjson m "$META" \
  '{jsonrpc:"2.0",id:1,method:"tools/call",params:{name:$t,arguments:$a,_meta:$m}}')

ORG_HEADER=()
[ -n "${BOT_ORG_ID:-}" ] && ORG_HEADER=(-H "X-Org-Id: $BOT_ORG_ID")

# Streamable HTTP mirrors body fields into headers so intermediaries can route
# without parsing the body, and the server MUST reject any mismatch (-32020):
#   MCP-Protocol-Version  == _meta."io.modelcontextprotocol/protocolVersion"
#   Mcp-Method            == .method
#   Mcp-Name              == .params.name  (required for tools/call)
# Tool names here are plain ASCII, so Mcp-Name needs no =?base64?…?= encoding.
# Accept must list both types: the server picks JSON or SSE per request.
RESP=$(curl -sS -m 10 -X POST "$URL" \
  -H "Authorization: Bearer $BOT_API_KEY" \
  -H "X-Config: $XCONFIG" \
  "${ORG_HEADER[@]}" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -H "MCP-Protocol-Version: $MCP_VERSION" \
  -H "Mcp-Method: tools/call" \
  -H "Mcp-Name: $TOOL" \
  -d "$BODY" 2>/dev/null) || { echo '{"ok":false,"reason":"network"}'; exit 0; }

# On an SSE response the JSON-RPC message arrives in `data:` lines — the last
# one is the response, earlier ones are progress notifications we don't use.
if ! jq -e . >/dev/null 2>&1 <<<"$RESP"; then
  RESP=$(grep '^data:' <<<"$RESP" | tail -1 | sed 's/^data: *//')
fi

jq -c '.result.structuredContent // {ok:false,reason:"bad_response",raw:(.result.content[0].text // .error.message // "unknown")}' <<<"$RESP" \
  2>/dev/null || echo '{"ok":false,"reason":"parse"}'
