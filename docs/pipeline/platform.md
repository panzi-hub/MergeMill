# Supported platform

macOS is the only supported host for this version.

The dispatcher clock and the lane-GC timer are launchd user agents. `install-dispatcher-timer.sh` and `install-gc-timer.sh` refuse every other operating system. Do not add a cron, systemd, or OpenClaw fallback to keep another host working.

The webhook wake (`dispatcher-wake.sh`, [webhook-wake.md](webhook-wake.md)) is not a clock. It runs the same `dispatcher-tick.sh` sooner and leaves the launchd agent installed and unchanged at its 300-second interval; it opens no port and wakes no sleeping Mac.

`install-dispatcher-timer.sh` sets `AbandonProcessGroup`. A finished tick must not kill the dev and review wrappers it just spawned. Reinstalling a plist without that key restores the kill.

A later version may adapt the same pipeline to another operating system. That adaptation is a new release, not a second path maintained in this tree.

GitHub-hosted macOS runners execute a credential-free native regression job on every pull request and push to `main`: project config loading, an empty `pending-review` queue, and one simulated dispatch with an observable result. Pipeline scripts use Bash 4.3+ features, so the job selects Homebrew Bash even though native `/bin/bash` on macOS is 3.2; the hooks layer is separately checked under native Bash. GitHub-hosted Ubuntu jobs only execute hermetic shell tests. Neither hosted runner is a supported deployment target.
