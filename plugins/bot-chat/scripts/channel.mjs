#!/usr/bin/env node
// bot-channel: local stdio MCP channel that bridges the remote bot HTTP MCP
// into this Claude Code session. Inbound only — outbound stays on the Stop
// hook / /bot command, so no extra tool schemas enter the context.
//
// Config comes ONLY from environment variables (same set as scripts/bot.sh);
// bot identity/config travels in the X-Config header, invisible to MCP tool
// semantics. The body carries only session_id/since.
// The active binding (session_id + room) is read from .claude/.bot-binding.json,
// written by /bot. No binding file → poller idles.
import { Server } from '@modelcontextprotocol/sdk/server/index.js'
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd()
const URL = process.env.BOT_API_URL || 'https://agentxapi.nx.run/bots.v1.BotService/McpServer'
const POLL_MS = Number(process.env.BOT_POLL_MS || 5000)

// Global-room mode is OUTBOUND-ONLY: every session on this host funnels into
// one shared room, so there is no meaningful "reply to a specific session" —
// inbound polling is disabled. (Also, the whole notification path is unusable
// on third-party providers like Bedrock anyway.)
const GLOBAL_MODE = !!process.env.BOT_GLOBAL_ROOM_NAME

// Validate config at initialization. Failing here surfaces as a server
// connection error in /mcp (stderr → debug log) and costs zero context —
// config/env details must never reach prompt-visible text.
const missing = ['BOT_ID', 'BOT_API_KEY'].filter(k => !process.env[k])
if (missing.length) {
  console.error(`bot-channel: missing env: ${missing.join(', ')} — refusing to start`)
  process.exit(1)
}

const XCONFIG = JSON.stringify({
  botId: process.env.BOT_ID,
  targetUserId: process.env.BOT_TARGET_USER_ID || '',
  requireMention: (process.env.BOT_REQUIRE_MENTION ?? 'true') !== 'false',
})

function binding() {
  try { return JSON.parse(readFileSync(join(ROOT, '.claude/.bot-binding.json'), 'utf8')) }
  catch { return null }
}

// MCP 2026-07-28 removed the initialize handshake: the protocol is stateless,
// so every request declares its own version and capabilities in params._meta
// (protocolVersion and clientCapabilities are both REQUIRED), and Streamable
// HTTP mirrors method/name into headers, which the server validates against
// the body (-32020 HeaderMismatch on any divergence).
const MCP_VERSION = '2026-07-28'
const MCP_META = {
  'io.modelcontextprotocol/protocolVersion': MCP_VERSION,
  'io.modelcontextprotocol/clientCapabilities': {},
  'io.modelcontextprotocol/clientInfo': { name: 'bot-channel', version: '1.0.0' },
}

async function callBot(tool, args) {
  const headers = {
    Authorization: `Bearer ${process.env.BOT_API_KEY || ''}`,
    'X-Config': XCONFIG,
    'Content-Type': 'application/json',
    // Both types: the server picks JSON or SSE per request.
    Accept: 'application/json, text/event-stream',
    'MCP-Protocol-Version': MCP_VERSION,
    'Mcp-Method': 'tools/call',
    'Mcp-Name': tool,
  }
  if (process.env.BOT_ORG_ID) headers['X-Org-Id'] = process.env.BOT_ORG_ID
  const res = await fetch(URL, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      jsonrpc: '2.0', id: 1, method: 'tools/call',
      params: { name: tool, arguments: args, _meta: MCP_META },
    }),
    signal: AbortSignal.timeout(10_000),
  })
  const j = (res.headers.get('content-type') || '').includes('text/event-stream')
    ? parseSse(await res.text())
    : await res.json()
  return j?.result?.structuredContent ?? null
}

// An SSE response carries the JSON-RPC message in `data:` lines — the last one
// is the response, earlier ones are progress notifications we don't use.
function parseSse(text) {
  const last = text.split(/\r?\n/).filter(l => l.startsWith('data:')).pop()
  if (!last) return null
  try { return JSON.parse(last.slice(5).trim()) } catch { return null }
}

const mcp = new Server(
  { name: 'bot-channel', version: '1.0.0' },
  {
    capabilities: { experimental: { 'claude/channel': {} } },
    // No `instructions`: the MCP server connects at session start, and its
    // instructions would enter the model context BEFORE the user runs /bot.
    // The plugin must stay inert until /bot, so we inject nothing here. Inbound
    // channel messages already arrive self-describing (<channel source=...>).
  },
)
await mcp.connect(new StdioServerTransport())

let since = null
async function tick() {
  const b = binding()
  if (!b?.session_id) return
  let r
  try { r = await callBot('bot_receive', { session_id: b.session_id, ...(since ? { since } : {}) }) }
  catch (e) { console.error(`bot-channel: poll failed: ${e.message}`); return }
  if (!r?.messages?.length) { if (r?.next_since) since = r.next_since; return }
  since = r.next_since ?? since
  for (const m of r.messages) {
    await mcp.notification({
      method: 'notifications/claude/channel',
      params: {
        content: m.text,
        meta: { from: String(m.from ?? ''), msg_id: String(m.id ?? '') },
      },
    })
  }
}
if (GLOBAL_MODE) {
  console.error('bot-channel: global-room mode — inbound polling disabled (outbound only)')
} else {
  setInterval(tick, POLL_MS)
  console.error(`bot-channel: polling every ${POLL_MS}ms`)
}
