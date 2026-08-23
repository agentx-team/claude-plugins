#!/usr/bin/env bash
# acp-chat unified CLI. One entry point for the daemon lifecycle + room control.
#
#   ./scripts/acp.sh [command] [options]
#
# With no command (or help/-h/--help) it prints usage. All state lives under
# ACP_STATE_DIR (default <plugin>/state); the daemon recovers it on every start.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export CLAUDE_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$ROOT}"
STATE_DIR="${ACP_STATE_DIR:-$ROOT/state}"
PIDFILE="$STATE_DIR/acp-chatd.pid"
LOG="$STATE_DIR/daemon.log"
ROOMS="$STATE_DIR/rooms.json"
ENTRY="$ROOT/bin/acp-chatd.mjs"

usage() {
  cat <<'EOF'
acp-chat — Kiro v3 ACP multi-room chat daemon

Usage: ./scripts/acp.sh <command> [options]

Daemon lifecycle:
  start [--fg]     Start the daemon (background; --fg runs in foreground).
                   Recovers all persisted rooms (bot bindings + ACP sessions).
  stop             Stop the daemon. State is PRESERVED — a later `start`
                   recovers every room. Does NOT leave any IM room.
  restart          Stop then start (reloads code + recovers state).
  status           Show daemon pid + the persisted rooms it manages.

Room control:
  rooms            List persisted rooms (alias of the room table in `status`).
  ping             Post a marker message into every live room. Use this when
                   several IM rooms share a name and you need to know WHICH one
                   the daemon is actually attached to — the room that receives
                   the marker is the live one; any other is orphaned and will
                   answer "no project configured for this channel".
  stop-all [--keep-control]
                   CLOSE AND EXIT ALL ROOMS: stop the daemon, then unbind every
                   room on the bot server (leaves the IM rooms) and clear the
                   local store. --keep-control keeps the control room; default
                   removes it too (a fresh one is created on next `start`).

Other:
  help, -h, --help  Show this message (also shown when no command is given).

Env: BOT_ID, BOT_API_KEY required. See README for the full variable list.
EOF
}

running() { [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }

require_bot_env() {
  if [ -z "${BOT_ID:-}" ] || [ -z "${BOT_API_KEY:-}" ]; then
    echo "acp-chat: BOT_ID and BOT_API_KEY must be exported (see README)" >&2
    exit 1
  fi
}

KIROPIDFILE="$STATE_DIR/kiro.pid"

# Reap the kiro ACP process group recorded in kiro.pid. The daemon normally
# kills its own kiro child on graceful shutdown; this is a BACKSTOP for the case
# where the daemon died without cleanup (e.g. kill -9), which would otherwise
# leave an orphaned `kiro-cli acp` (+ its acp-server.js child) behind.
reap_kiro() {
  [ -f "$KIROPIDFILE" ] || return 0
  local kpid; kpid="$(cat "$KIROPIDFILE" 2>/dev/null || true)"
  if [ -n "$kpid" ] && kill -0 "$kpid" 2>/dev/null; then
    echo "acp-chat: reaping kiro process group (pid $kpid)…"
    kill -TERM -"$kpid" 2>/dev/null || kill -TERM "$kpid" 2>/dev/null || true
    for _ in 1 2 3 4 5; do kill -0 "$kpid" 2>/dev/null || break; sleep 0.4; done
    kill -KILL -"$kpid" 2>/dev/null || kill -KILL "$kpid" 2>/dev/null || true
  fi
  rm -f "$KIROPIDFILE"
}

stop_daemon() {
  if running; then
    local pid; pid="$(cat "$PIDFILE")"
    echo "acp-chat: stopping daemon (pid $pid)…"
    kill "$pid" 2>/dev/null || true
    # Give the daemon its graceful window: it awaits kiro's exit before quitting.
    for _ in $(seq 1 12); do kill -0 "$pid" 2>/dev/null || break; sleep 0.4; done
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$PIDFILE"
  reap_kiro   # backstop: clean up kiro even if the daemon couldn't
}

do_start() {
  require_bot_env
  command -v node >/dev/null 2>&1 || { echo "acp-chat: node not found in PATH" >&2; exit 1; }
  command -v kiro-cli >/dev/null 2>&1 || {
    echo "acp-chat: kiro-cli not found in PATH" >&2; exit 1; }
  mkdir -p "$STATE_DIR"
  touch "$LOG"
  if running; then
    echo "acp-chat: already running (pid $(cat "$PIDFILE")). Use restart to recycle."
    exit 0
  fi
  if [ "${1:-}" = "--fg" ]; then
    exec node "$ENTRY"
  fi
  nohup node "$ENTRY" >>"$LOG" 2>&1 &
  echo $! > "$PIDFILE"
  local from; from=$(( $(wc -l < "$LOG") + 1 ))
  sleep 1
  if running; then
    echo "acp-chat: started (pid $(cat "$PIDFILE")). Recovered state from $ROOMS."
    # Recovery is async; wait for it to finish, then surface anything the user
    # must act on. A re-bind means the server had dropped the binding and minted
    # a BRAND-NEW IM room — the old same-named room is orphaned, and typing
    # there yields "no project configured for this channel" from the AgentX agent.
    local new_log=""
    for _ in $(seq 1 10); do
      new_log="$(tail -n "+$from" "$LOG" 2>/dev/null || true)"
      case "$new_log" in *"polling every"*) break ;; esac
      sleep 1
    done
    case "$new_log" in *"this is a NEW IM room"*)
      echo
      echo "acp-chat: ⚠️  a room binding had expired, so the server created a FRESH IM room:"
      printf '%s\n' "$new_log" | grep "this is a NEW IM room" | sed 's/^/  /'
      echo "  → Accept the new room invite and chat THERE. The old same-named room is"
      echo "    orphaned; messages typed in it answer \"no project configured for this"
      echo "    channel\" because they fall through to the AgentX agent."
      ;;
    esac
    case "$new_log" in *"re-bind FAILED"*)
      echo
      echo "acp-chat: ⚠️  a room could not be re-bound (it can neither send nor receive):"
      printf '%s\n' "$new_log" | grep "re-bind FAILED" | sed 's/^/  /'
      ;;
    esac
    echo "acp-chat: tail -f \"$LOG\" for activity."
  else
    echo "acp-chat: failed to start — see $LOG" >&2
    exit 1
  fi
}

do_status() {
  if running; then echo "daemon: RUNNING (pid $(cat "$PIDFILE"))"; else echo "daemon: stopped"; fi
  if [ ! -f "$ROOMS" ]; then echo "persisted rooms: none yet ($ROOMS)"; return; fi
  # Probe the SERVER for each room's live delivery binding. A persisted room
  # whose binding is gone cannot receive: the IM room you see is orphaned, and
  # messages typed there fall through to the AgentX agent ("no project
  # configured for this channel"). Only a live binding means a live room.
  if [ -n "${BOT_ID:-}" ] && [ -n "${BOT_API_KEY:-}" ]; then
    ACP_ROOT="$ROOT" node --input-type=module <<'NODE'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
const { cfg } = await import(join(process.env.ACP_ROOT, 'src/config.mjs'))
const { bot } = await import(join(process.env.ACP_ROOT, 'src/bot-client.mjs'))
let state
try { state = JSON.parse(readFileSync(join(cfg.stateDir, 'rooms.json'), 'utf8')) } catch { state = { rooms: [] } }
console.log(`persisted rooms (${state.rooms.length}):`)
let dead = 0
for (const r of state.rooms) {
  const st = await bot.status(r.botSid)
  const live = st?.bound ? 'bound' : 'NOT BOUND'
  if (!st?.bound) dead++
  console.log(`  - ${r.roomName}${r.control ? ' [control]' : ''}  binding=${live}  cwd=${r.cwd}  acp=${r.acpSessionId || 'none'}  handle=${r.botSid}`)
}
if (dead) console.log(`\n⚠️  ${dead} room(s) have no server binding. Next \`start\` re-binds them, which\n    creates a FRESH IM room — the old same-named room is orphaned and will\n    answer "no project configured for this channel" if you type in it.`)
NODE
  elif command -v jq >/dev/null 2>&1; then
    echo "persisted rooms ($(jq '.rooms | length' "$ROOMS")) — export BOT_ID/BOT_API_KEY to also show live binding state:"
    jq -r '.rooms[] | "  - \(.roomName)\(if .control then " [control]" else "" end)  cwd=\(.cwd)  acp=\(.acpSessionId // "none")  handle=\(.botSid)"' "$ROOMS"
  else
    echo "persisted rooms: $ROOMS (install jq or export BOT_ID/BOT_API_KEY for details)"
  fi
}

# Post a marker into every live room. The ONLY reliable way to tell which of
# several same-named IM rooms the daemon is attached to: the bot MCP API never
# exposes a room/channel id, so identity can only be established by observing
# which room a message lands in.
do_ping() {
  require_bot_env
  if [ ! -f "$ROOMS" ]; then echo "acp-chat: no rooms persisted yet."; return; fi
  ACP_ROOT="$ROOT" node --input-type=module <<'NODE'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
const { cfg } = await import(join(process.env.ACP_ROOT, 'src/config.mjs'))
const { bot } = await import(join(process.env.ACP_ROOT, 'src/bot-client.mjs'))
let state
try { state = JSON.parse(readFileSync(join(cfg.stateDir, 'rooms.json'), 'utf8')) } catch { state = { rooms: [] } }
const mark = `ACP-LIVE-${new Date().toISOString().slice(11, 19).replace(/:/g, '')}`
for (const r of state.rooms) {
  const text = [
    `🔎 **${mark}** — this is the LIVE "${r.roomName}" room${r.control ? ' (control)' : ''}.`,
    '',
    `cwd: \`${r.cwd}\``,
    '',
    'Chat HERE. If you were typing in another room with the same name and got',
    '"no project configured for this channel", that room is orphaned (no delivery',
    'binding) — leave it and use this one.',
  ].join('\n')
  const res = await bot.send(r.botSid, text)
  const how = res?.ok ? `delivered (${mark})` : `FAILED: ${res?.reason || 'unknown'}`
  console.log(`  - ${r.roomName}  handle=${r.botSid}  → ${how}`)
}
console.log(`\nLook for "${mark}" in your IM client. The room that shows it is the live one.`)
NODE
}

# Close and exit ALL rooms: stop daemon, unbind every room on the server, clear
# the store. The daemon MUST be stopped first so it can't re-poll/rewrite state
# mid-purge. ACP sessions are left on kiro's disk (harmless — the cleared store
# means they are never reloaded).
do_stop_all() {
  require_bot_env
  local keep_control="no"
  [ "${1:-}" = "--keep-control" ] && keep_control="yes"
  stop_daemon
  if [ ! -f "$ROOMS" ]; then echo "acp-chat: no rooms to close."; return; fi
  ACP_KEEP_CONTROL="$keep_control" ACP_ROOT="$ROOT" node --input-type=module <<'NODE'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
const { cfg } = await import(join(process.env.ACP_ROOT, 'src/config.mjs'))
const { bot } = await import(join(process.env.ACP_ROOT, 'src/bot-client.mjs'))
const FILE = join(cfg.stateDir, 'rooms.json')
let state
try { state = JSON.parse(readFileSync(FILE, 'utf8')) } catch { state = { schema: 1, rooms: [] } }
const keepControl = process.env.ACP_KEEP_CONTROL === 'yes'
const kept = []
let closed = 0
for (const r of state.rooms) {
  if (keepControl && r.control) { kept.push(r); continue }
  const res = await bot.unbind(r.botSid)
  console.log(`  closed "${r.roomName}" (${r.botSid}) → was_bound=${res?.was_bound ?? '?'}`)
  closed++
}
writeFileSync(FILE, JSON.stringify({ schema: 1, rooms: kept }, null, 2))
console.log(`acp-chat: closed ${closed} room(s); ${kept.length} kept.`)
NODE
  echo "acp-chat: all rooms closed. Run './scripts/acp.sh start' for a fresh control room."
}

CMD="${1:-help}"; shift || true
case "$CMD" in
  start)              do_start "${1:-}" ;;
  stop)               stop_daemon; echo "acp-chat: stopped. State preserved — run start to recover." ;;
  restart)            stop_daemon; do_start "${1:-}" ;;
  status|rooms)       do_status ;;
  ping)               do_ping ;;
  stop-all|close-all) do_stop_all "${1:-}" ;;
  help|-h|--help|"")  usage ;;
  *)                  echo "acp-chat: unknown command '$CMD'"; echo; usage; exit 2 ;;
esac
