# claude-plugins

The `agentx-plugins` Claude Code plugin marketplace (remote `agentx-team/claude-plugins`): plugins
that bundle agents, skills, commands, hooks and MCP configuration. Users install them with
`claude plugin install <name>@agentx-plugins`, and the workspace consumes one skill straight from
the working tree: `~/Workspace/skills/wiki` is a symlink to `plugins/dev-studio/skills/wiki`.

## Commands

```bash
# Validate the marketplace manifest (run from the repo root)
claude plugin validate .

# Validate a team plugin's CMA manifest: references resolve, skills present, no nesting
(cd plugins/dev-studio && python3 scripts/cma/check.py)
(cd plugins/agent-team-scaffold && python3 scripts/cma/check.py)

# Dry-run: print the resolved Claude Managed Agents JSON for every workflow
(cd plugins/dev-studio && python3 scripts/cma/build.py)
(cd plugins/agent-team-scaffold && python3 scripts/cma/build.py)   # needs pyyaml

# Try a plugin from this checkout
claude plugin marketplace add /home/core/Workspace/projects/foundation/claude-plugins
claude plugin install <name>@agentx-plugins

# Publish: push to main, then on each consumer
claude plugin marketplace update agentx-plugins
```

There is no build step and no test suite. `plugins/agent-team-scaffold/bin/cma-deploy` (dry-run by
default) deploys that plugin to Claude Managed Agents.

## Layout

- `.claude-plugin/marketplace.json` — the marketplace: name `agentx-plugins`, `pluginRoot`
  `./plugins`, one entry per published plugin.
- `plugins/dev-studio/` — cloud-native delivery agent team; also carries the shared skills under
  `skills/` (`wiki`, `utility/`, `planning/`, `generation/`, `review/`, `ops/`, `acceptance/`,
  `marketing/`).
- `plugins/agent-team-scaffold/` — reference agent-team plugin (marketplace name `agent-team`)
  showing every plugin primitive; `dev-studio` follows its layout.
- `plugins/bot-chat/` — binds a session to an IM room, two-way, via an MCP channel (Node).
- `plugins/bot-notify/` — outbound-only notifications to an IM room (bash only).
- `plugins/agent-scratch/` — session utilities (marketplace name `scratch`).
- `plugins/acp-chat/` — Kiro CLI ACP multi-room chat daemon (Node). Not a marketplace plugin: it
  has no `.claude-plugin/plugin.json` and no marketplace entry.

Inside a plugin: `.claude-plugin/plugin.json` (required), then optional `agents/`, `skills/`,
`commands/`, `hooks/hooks.json`, `rules/`, `.mcp.json`, `scripts/`, `bin/`, `memory/`, `docs/`.

## Rules

- A plugin's `name` in `marketplace.json` is an immutable slug. Change `displayName` for a new
  label; if a rename is unavoidable, add it to the top-level `renames` map.
- The marketplace name differs from the directory for two plugins: `agent-team` is
  `plugins/agent-team-scaffold`, `scratch` is `plugins/agent-scratch`.
- `plugins/dev-studio/skills/wiki` is live: the workspace's `wiki` skill resolves to it through a
  symlink, so an edit takes effect in the owner's sessions immediately, before any commit. Keep
  the directory name and `SKILL.md` location stable.
- `plugins/dev-studio/skills/wiki/framework/` is vendored from the upstream obsidian-wiki project.
  Its manuals keep upstream paths on purpose; the path mapping is explained in the skill's
  `SKILL.md`. Do not rewrite them wholesale.
- Hooks and scripts must locate files through `${CLAUDE_PLUGIN_ROOT}`, never an absolute path:
  installed plugins run from a cache copy, not from this checkout.
- After changing `agents/`, `skills/`, `commands/workflows/` or `scripts/cma/cma.yaml` in
  `dev-studio` or `agent-team-scaffold`, rerun that plugin's `scripts/cma/check.py`.
- A new plugin needs both `plugins/<dir>/.claude-plugin/plugin.json` and an entry in
  `.claude-plugin/marketplace.json`; bump `version` in `plugin.json` when shipping a change.
- `plugins/acp-chat/state/` is runtime state (pid files, daemon log, room table). Do not edit it
  by hand, and do not commit changes to `state/rooms.json`.
- No tokens or bot credentials in the repo; plugins read them from the user's environment or
  local config at run time.
- `README.md` mentions an `/external_plugins` directory that does not exist here.

## Read when

| When you are | Read |
|---|---|
| Adding or renaming a plugin, or declaring a skill bundle | `README.md` |
| Building a new agent-team plugin or looking up a plugin primitive | `plugins/agent-team-scaffold/README.md` |
| Designing roles, hand-offs and coordination rules | `plugins/agent-team-scaffold/docs/agent-roster.md`, `plugins/agent-team-scaffold/docs/coordination-rules.md` |
| Working on memory stores and seeds | `plugins/agent-team-scaffold/docs/memory-and-dreams.md`, `plugins/<plugin>/memory/README.md` |
| Deploying to Claude Managed Agents | `plugins/agent-team-scaffold/docs/platform-guide.zh.md`, `plugins/agent-team-scaffold/docs/platform-design.zh.md` |
| Changing the delivery team (roles, workflows, hooks) | `plugins/dev-studio/README.md`, `plugins/dev-studio/docs/agent-roster.md`, `plugins/dev-studio/docs/coordination-rules.md` |
| Changing the `wiki` skill | `plugins/dev-studio/skills/wiki/SKILL.md`, then `references/capabilities.md` beside it |
| Changing IM room binding or notifications | `plugins/bot-chat/README.md`, `plugins/bot-notify/README.md` |
| Changing the bot MCP API client | `plugins/bot-chat/docs/bot-api-implementation.md` |
| Changing the ACP chat daemon | `plugins/acp-chat/README.md`, `plugins/acp-chat/docs/multi-room-delivery.md` |
| Changing the session scan or takeover commands | `plugins/agent-scratch/README.md` |
