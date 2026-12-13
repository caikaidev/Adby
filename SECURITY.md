# Security policy

## Reporting a vulnerability

Do not post credentials, private project details, device identifiers, logs, or
screenshots in public channels. Report vulnerabilities through the maintainer's
private channel without including vulnerability details or sensitive data in a
public place.

Once a private channel is available, include the affected version, a minimal
reproduction using synthetic data, the expected behavior, and the impact.
There is no guaranteed response time or long-term support commitment.
Use the latest version when checking whether a problem still occurs.

## Trust boundaries

- Project actions in `.adby.json` execute shell commands with your user rights.
  Only open projects and run actions that you trust.
- The terminal and adb run locally with the permissions of your account. The bundled scrcpy-server runs on the selected device with shell permissions while the mirror is shown; its local forward is removed once connected and its SHA-256 is checked before it is pushed.
  Only connect devices you are authorized to debug.
- Diagnostic logs and script transcripts may contain project paths, package
  names, device identifiers, command arguments, and application output.
- Screenshots, UI hierarchies, and design review exports are not automatically
  redacted. Review every file before sharing it.
- Diagnostic bundles are exported locally. Adby does not automatically upload
  them. Packaging uses ad-hoc signing, not Developer ID signing or notarization.

## Safe contributions

Use `com.example.*`, `example.com`, invented device identifiers, and neutral
paths in examples and tests. Do not add real application data, customer
information, secrets, diagnostic bundles, or captures from private projects.
See [CONTRIBUTING.md](CONTRIBUTING.md).
