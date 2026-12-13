# Project configuration

Adby works with any Gradle Android project. An optional `.adby.json` in the project root adds the app package, toolbar actions and extra source folders.

## Attach a project

1. Click **Choose Project…** at the left of the toolbar and choose the folder that contains `gradlew`. The toolbar then shows the folder name; hover it for the full path, or open its menu for **Choose Project… / Open in Finder / Copy Path**. The project is restored on next launch.
2. Pick the device in the device picker (refresh button next to it).
3. In Logcat, check the App dropdown and click ▶ to stream logs.
4. Click an action button on the right of the toolbar to build or install. The **Task Output** drawer opens under the terminal.

When you switch projects, the embedded terminal restarts in the new project root, unless a command is running in it (see [workspace.md](workspace.md#embedded-terminal)).

## App package

Logcat filtering, **Restart**-style scripts (`$ADBY_PACKAGE`) and the page inspector use the selected package. Adby picks it in this order:

1. The package you last picked for this project in the App dropdown.
2. `package` in `.adby.json`.
3. The literal `applicationId` in `app/build.gradle(.kts)`; other top-level modules are checked next.

If that id is not installed but `<applicationId>.<suffix>` is (for example `.debug` from `applicationIdSuffix`), the installed variant is selected. Ids computed in Gradle code (`applicationId = someVariable`) are not detected; set `package` in the config for those. With none of the above, the first debuggable app on the device is selected.

## `.adby.json`

Example (also in [`examples/.adby.json`](../examples/.adby.json)):

```json
{
  "package": "com.example.app",
  "actions": [
    {
      "id": "build-install",
      "title": "Build & Install",
      "command": "./scripts/build-install.sh",
      "requiresDevice": true,
      "confirm": false
    },
    {
      "id": "restart",
      "title": "Restart App",
      "command": "adb -s \"$ADBY_DEVICE_SERIAL\" shell am force-stop \"$ADBY_PACKAGE\" && adb -s \"$ADBY_DEVICE_SERIAL\" shell monkey -p \"$ADBY_PACKAGE\" 1",
      "confirm": false
    }
  ],
  "sourceRoots": ["../shared-ui"]
}
```

| Key | Meaning |
|---|---|
| `package` | App package for Logcat and scripts. Optional when `applicationId` can be detected. |
| `actions` | Toolbar buttons. `id`, `title` and `command` are required. |
| `actions[].requiresDevice` | Default **true**: the button is disabled while the selected device is missing, offline or unauthorized. Set `false` for pure build commands. |
| `actions[].confirm` | Default false. `true` asks before running. |
| `sourceRoots` | Extra folders, relative to the project or absolute, that the page inspector searches for colors, drawables and source. Use it for libraries outside the project folder, such as composite builds in sibling folders. |
| `sourceEditor` | Optional `{ "executable": "/absolute/path/to/code", "arguments": ["--goto", "{path}:{line}"] }`. Used by the preview's external-open button; arguments are not shell-evaluated. See [source search](sources.md). |

Without a config file, two actions are shown: `Build` (`./gradlew :app:assembleDebug`) and `Build & Install`, which assumes `app/build/outputs/apk/debug/app-debug.apk`. For flavors, split APKs or custom APK names, point an action at your own install script.

The format is JSON so the app needs no YAML dependency. It may change before 1.0.

## Script environment

Actions run through `/bin/zsh -lc` in the current checkout: the toolbar project directory for the primary checkout, or the matching module directory inside a linked worktree (falling back to the worktree root). The launch target is snapshotted, so switching checkout or device does not move a running script. Each checkout runs against its own bound device. Do not run scripts from repositories you do not trust.

| Variable | Value |
|---|---|
| `ADBY_DEVICE_SERIAL` | Device bound to this checkout; use `adb -s "$ADBY_DEVICE_SERIAL"`. |
| `ADBY_PACKAGE` | Selected app package. |
| `ADBY_PROJECT_DIR` | Project root. |
| `ANDROID_SERIAL` | Set when the checkout's device is online, so plain `adb` targets it. |

Commands that pass their own `-s`/`-d`, and child processes that ignore `ANDROID_SERIAL`, are not controlled by Adby. The embedded terminal gets the same variables.
