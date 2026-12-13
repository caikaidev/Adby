# Diagnostic logs

Adby keeps a local diagnostic log so problems can be reported and traced after the fact. Nothing is uploaded.

- **Location:** `~/Library/Logs/Adby/`. Each launch writes `adby-<yyyyMMdd-HHmmss>.log`; a file rolls over to `…-2.log` at 4 MB, and only the 15 newest files are kept.
- **Script transcripts:** each Build / Install / custom action writes its full stdout+stderr to `scripts/<time>-<action-id>.log`, with a header (command, project, device, package) and a footer (exit code or signal, duration). Each transcript is capped at 20 MB; the 60 newest are kept. The main log links to the transcript path.
- **What is recorded:** session header (macOS, CPU, executable, PATH, `adb`/`android`/`rg` paths, the `adb` version and the bundled scrcpy-server version and path); device list changes, disconnect/reconnect and selection changes; project/config loading and parse errors; package scans and app process (PID) changes; Logcat start/stop with received and dropped line counts (drops are summarized at most every 10 s); mirror sessions (push/forward commands, scrcpy-server output, connection and first-frame timing, video size changes, stop reasons); terminal shell start/stop/exit; page-inspector captures, each ADB/CLI call and source search; Base Rule add/delete; uncaught exceptions with call stack; normal quit.
- **ADB commands:** one-off commands are logged with exit code, duration and output size. Polling commands (`adb devices`, `ps`, every 3–8 s) are logged only when they fail or take more than 5 s. A failing command also logs a head/tail excerpt of its output.
- **Not recorded:** Logcat line contents (use the Logcat copy button), terminal keystrokes/output, and environment variables other than PATH.
- **Reporting a problem:** use the log icon in the status bar (or the **Help** menu) → **Export Diagnostic Bundle…**. It zips the log directory plus any `Adby*` crash reports from `~/Library/Logs/DiagnosticReports`. The same menu has **Open Log Folder**, **Show Current Log in Finder** and **Copy Log Folder Path**.
- Script commands from `.adby.json` and project paths appear in the log as written; check the bundle before sharing it outside your team.
