# Alpine Upgrade: maintainer notes

One POSIX `sh` script, `alpine-upgrade.sh`, run with `wget | sh`. It must work with BusyBox tools and with `apk` versions 2 and 3.

## Decisions and why

- **Everything runs from `main()` on the last line.** A partial download can't run half a script, and replacing BusyBox mid-upgrade can't affect a script that's still being read.
- **Stdin is `/dev/null`, and prompts read `/dev/tty`.** With `wget | sh`, stdin is the script.
- **The latest release comes from `latest-releases.yaml`.** Branch directories appear on mirrors before the release: `v3.25/` is dated 2026-11-09, but 3.25.0 shipped on 2026-12-03.
- **`wget` saves to a file instead of a pipe.** Some sessions ignore `SIGPIPE`. There, `wget` prints `write error: Broken pipe` when the reader stops early. To reproduce it, run `trap '' PIPE` first.
- **The simulation uses `--no-self-upgrade`.** Without it, `apk` warns that the simulation is unreliable when `apk-tools` has an update.
- **Left-behind packages come from `apk policy` plus the simulation.** `apk list --orphaned` listed every installed package, and `apk version` missed packages that the new release dropped.
- **Lost services are a separate warning.** `apk` can keep a dropped package, such as `postgresql16`, but remove its `-openrc` subpackage. The service then disappears without an error.
- **Account files can't be replaced or merged.** The default `shadow` has a blank root password.
- **`mkinitfs` needs an explicit kernel version** after an upgrade, because the running kernel's modules are gone.
- **`vimdiff` is its own package.** The `vim` package doesn't include the command.
- **`alpine-keys` is refreshed before switching.** Version 2.1 (Alpine 3.11 and earlier) lacks the current x86_64 key. Version 2.4 (Alpine 3.12) has it.
- **`sdiff` and `vimdiff` write to `/dev/tty`.** Regular output goes through a pipe to the log, which breaks full-screen editors.
- **`stop_log` has a time limit.** A service that `apk` restarts can inherit the log pipe and hold it open.

## Testing

Test in virtual machines. For QEMU on Windows with WHPX, a warm reboot hangs even on an untouched Alpine install, so do a cold boot instead.
