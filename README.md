# Alpine Upgrade

An interactive script that upgrades Alpine Linux to the latest stable release. It simulates the upgrade first, warns you about packages and services that might break, and helps you merge configuration changes.

> [!WARNING]
> This script comes with no guarantee. An upgrade can break services or leave the system unbootable. Before you run it, make a full backup or snapshot that you know how to restore.

```console
Alpine Upgrade

==> Checking releases
    Installed    3.24.4 (v3.24)
    Latest       3.25.1 (v3.25)
    Log          /root/alpine-upgrade.log

==> Simulating the upgrade
    Purging      2 packages
    Replacing    30 packages
    Upgrading    49 packages

WARNING: These packages will stay on an old version.
    They might stop working. Packages that aren't in the new release also
    get no more security updates.

      postgresql16 16.16-r0 (not in the new release)

Apply these changes? [y/N]:
```

## Installation

You don't need to install anything. The script uses tools that are part of a standard Alpine installation.

Before you start, make sure that you have:

- Alpine Linux 3.12 or later, installed to disk in `sys` mode. For older releases, see [Troubleshooting](#troubleshooting-and-help).
- Root access.
- An internet connection.
- An interactive terminal. The script asks before it changes anything, so it can't run unattended.
- A backup or snapshot.

## Usage

### Upgrade to the latest release

1. Read the [release notes](https://alpinelinux.org/releases/) for every release after yours.

1. Run the script as root:

   ```sh
   wget -qO- https://raw.githubusercontent.com/ethanpil/alpine-upgrade/main/alpine-upgrade.sh | sh
   ```

   If you're not logged in as root, use `doas`:

   ```sh
   wget -qO- https://raw.githubusercontent.com/ethanpil/alpine-upgrade/main/alpine-upgrade.sh | doas sh
   ```

1. Check the simulation results and warnings, and then confirm the upgrade.

1. If the script shows `grub-install` commands, check them against your disk layout, and then run them.

1. Reboot:

   ```sh
   reboot
   ```

If the system is already on the latest release, the script offers to install package updates instead.

### Read the script before you run it

```sh
wget https://raw.githubusercontent.com/ethanpil/alpine-upgrade/main/alpine-upgrade.sh
less alpine-upgrade.sh
sh alpine-upgrade.sh
```

### Merge configuration files

When a package has a new default for a file that you changed, `apk` keeps your file and saves the default as `FILE.apk-new`. After the upgrade, the script shows the differences and asks what to do with each file:

| Choice | Result |
|---|---|
| `k` | Keep your file and delete the new default. |
| `m` | Merge one change at a time with `sdiff`. The script installs `diffutils` temporarily if it's missing. |
| `v` | Merge side by side with `vimdiff`. Available if `vimdiff` is installed. The script offers to install it before the upgrade. |
| `u` | Replace your file with the new default. |
| `l` | Decide later. To continue the review, run the script again. |

The script doesn't offer every choice for every file:

- **Account files** (`passwd`, `shadow`, `group`, and `gshadow`): keep or decide later. The defaults have none of your accounts and a blank root password.
- **System-specific files**, such as `fstab` and `hosts`: keep, merge, or decide later.

### Environment variables

The script has no command-line options or configuration file. All environment variables are optional.

| Variable | Purpose | Default |
|---|---|---|
| `NO_COLOR` | Turns off colors when set to any non-empty value. | Not set |
| `EDITOR` | Editor for the `eb` (edit both) command in `sdiff`. | `vi` |
| `HOME` | Directory for the log file. | `/root` |

When you use a pipe, set variables for `sh`, not for `wget`. For example: `wget -qO- URL | NO_COLOR=1 sh`.

### Files that the script creates

| Path | Contents |
|---|---|
| `~/alpine-upgrade.log` | Full log of every run, readable only by its owner. It includes configuration file differences, so check it for secrets before you share it. |
| `/etc/apk/repositories.bak.DATE` | Your previous repository list. |
| `/root/config-backup.DATE/` | Original versions of the configuration files that you merged or replaced. |

## How it works

1. **Checks the system.** The script stops on diskless and data mode installs, edge and pre-release versions, mixed repositories, and systems with a separate `/usr` filesystem.
1. **Finds the latest release.** It reads Alpine's release metadata, not the mirror's directory listing, because directories for new branches appear weeks before the release.
1. **Refreshes the signing keys.** Systems last updated before late 2021 don't trust the current repositories without this step.
1. **Switches the repositories and simulates the upgrade.** If anything fails or you cancel, it restores your repository list.
1. **Reports problems.** It lists packages that stay on an old version and enabled services that lose their startup script.
1. **Upgrades** with `apk upgrade --available`, as Alpine recommends for release upgrades.
1. **Reviews configuration files** and shows any remaining boot loader steps.

### Tested upgrades

These upgrades ran in x86_64 virtual machines, and each system booted afterward:

| From | To | Firmware | Boot loader |
|---|---|---|---|
| 3.12.12 | 3.25.1 | BIOS | syslinux |
| 3.16.9 | 3.25.1 | BIOS | syslinux |
| 3.19.9 | 3.25.1 | UEFI | GRUB |
| 3.22.8 | 3.25.1 | UEFI | GRUB |
| 3.23.8 | 3.25.1 | BIOS | syslinux |
| 3.24.4 | 3.25.1 | BIOS and UEFI | syslinux and GRUB |

The script hasn't been tested on physical hardware or other architectures.

## Troubleshooting and help

**`UNTRUSTED signature` error**

Releases before 3.12 don't have the current signing keys. Upgrade to 3.12 manually, and then run the script again. The script restores your repository list when this happens.

**The upgrade was interrupted**

Don't reboot. The kernel and its boot image might not match. Finish the upgrade first:

```sh
apk upgrade --available
```

If the system boots with GRUB, also run `grub-install`.

**A service doesn't start after the upgrade**

The new release might not include the package anymore. Look for the warnings in the log:

```sh
grep -A 12 WARNING ~/alpine-upgrade.log
```

Then install a supported version of the package and migrate its data.

To report a problem, [open an issue](https://github.com/ethanpil/alpine-upgrade/issues). Include your starting release and the relevant part of the log.

## Contributing

1. Check your changes with [ShellCheck](https://www.shellcheck.net/):

   ```sh
   shellcheck -s sh alpine-upgrade.sh
   ```

1. Run a full upgrade in a disposable virtual machine. There's no automated test suite.

1. Open a pull request that says which releases you tested.

Keep the script compatible with POSIX `sh` and BusyBox, and with `apk` versions 2 and 3.

## License

MIT. See [LICENSE](LICENSE).
