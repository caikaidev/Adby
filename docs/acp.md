# Agent protocol configuration

Adby discovers ACP agents from an `acp.json` file. The file uses the same
`agent_servers` schema as Android Studio and Zed, so any ACP host can share it.
Agent names are arbitrary: Adby lists every entry and never depends on a
specific vendor or executable name.

## Where Adby looks

1. `$ADBY_ACP_CONFIG`, when set to an absolute file path.
2. `<project>/.adby/acp.json`
3. `<project>/acp.json`
4. `~/.android/studio/agent/acp.json`
5. `~/.config/zed/settings.json`

The first readable file with at least one `agent_servers` entry wins. Use
**Import acp.json…** in the agent window to load another file explicitly; the
imported path is remembered.

## Format

```json
{
  "agent_servers": {
    "example-agent": {
      "command": "/opt/example-agent/bin/agent",
      "args": ["acp"],
      "env": {
        "EXAMPLE_AGENT_HOME": "/opt/example-agent"
      }
    },
    "host-managed-agent": {
      "version": "1.0.0"
    }
  }
}
```

| Key | Meaning |
|---|---|
| `command` | Executable to launch. Entries with a command are launchable. |
| `args` | Arguments passed to the executable. Defaults to `[]`; ACP agents usually need `["acp"]`. |
| `env` | Extra environment variables for the child process. |
| `version` | Required for host-managed entries that do not expose a command. They are listed but cannot be launched by Adby. |

## Selection and sessions

- Adby restores the last selected entry when it still exists; otherwise it
  selects the first launchable entry in sorted order.
- Each entry becomes one child process and one ACP session. The protocol version,
  capabilities, models, modes, authentication, permissions and commands come
  from the agent's ACP handshake.
- New sessions use the agent's default model unless the in-app model picker has
  a remembered choice for that executable.
- Login uses the `_meta.terminal-auth` command advertised by the agent, translated
  to the executable Adby launched.

There is no per-vendor branch in the app. If an agent speaks ACP, configure its
`command` and it works.
