#!/bin/sh
# Upgrade an Alpine Linux "sys" mode install to the latest stable release.
# https://github.com/ethanpil/alpine-upgrade
#
# WARNING: This script comes with no guarantee. An upgrade can break services or
# leave the system unbootable. Before you run it, make a full backup or snapshot
# that you know how to restore.
#
# Everything runs from main(), which is called on the last line. That way, a
# partial download (wget | sh) or a busybox upgrade can't run half a script.
set -eu

REPO_FILE=/etc/apk/repositories
RELEASES_URL=https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases
MERGE_PKG=.alpine-upgrade-merge
LOG_FILE=${HOME:-/root}/alpine-upgrade.log

BACKUP_FILE=
CONFIG_BACKUP=
LOG_PIDS=
STAGE=check
WORK=

# --- Output -------------------------------------------------------------------

setup_colors() {
    BOLD='' RED='' GREEN='' YELLOW='' BLUE='' RESET=''
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
        _esc=$(printf '\033')
        BOLD="${_esc}[1m" RED="${_esc}[1;31m" GREEN="${_esc}[1;32m"
        YELLOW="${_esc}[1;33m" BLUE="${_esc}[1;34m" RESET="${_esc}[0m"
    fi
}

step() { printf '\n%s==>%s %s%s%s\n' "$BLUE" "$RESET" "$BOLD" "$*" "$RESET"; }
info() { printf '    %s\n' "$@"; }
field() { printf '    %-12s %s\n' "$1" "$2"; }
success() { printf '\n%s==> %s%s\n' "$GREEN" "$*" "$RESET"; }
indent() { sed 's/^/    /'; }

# Print a warning. The first argument is the headline, the rest are details.
warn() {
    printf '\n%sWARNING:%s %s%s%s\n' "$YELLOW" "$RESET" "$BOLD" "$1" "$RESET"
    shift
    [ $# -eq 0 ] || info "$@"
}

die() {
    printf '\n%sERROR:%s %s\n' "$RED" "$RESET" "$*" >&2
    exit 1
}

show_diff() {
    diff -u "$1" "$2" | sed "s/^-.*/$RED&$RESET/; s/^+.*/$GREEN&$RESET/" | indent
}

# Read one line from the terminal into REPLY, and add it to the log.
ask() {
    printf '%s%s%s ' "$BOLD" "$1" "$RESET"
    read -r REPLY </dev/tty || die "could not read a reply from the terminal."
    [ -z "$LOG_PIDS" ] || printf '%s\n' "$REPLY" >"$WORK/log"
}

confirm() {
    echo
    ask "$1 [y/N]:"
    case "$REPLY" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

# --- Log ----------------------------------------------------------------------

# Copy all output to the log, without colors.
start_log() {
    (umask 077; : >>"$LOG_FILE") || die "could not write to $LOG_FILE."
    chmod 600 "$LOG_FILE"
    printf '\n===== alpine-upgrade started %s =====\n' "$(date)" >>"$LOG_FILE"
    mkfifo "$WORK/out" "$WORK/log"
    exec 3>&1 4>&2
    (trap '' HUP INT TERM; exec sed "s/$(printf '\033')\[[0-9;]*m//g" <"$WORK/log" >>"$LOG_FILE") &
    LOG_PIDS=$!
    (trap '' HUP INT TERM; exec tee "$WORK/log" <"$WORK/out" >&3) &
    LOG_PIDS="$! $LOG_PIDS"
    exec >"$WORK/out" 2>&1
}

# Finished background processes stay as zombies until the shell collects them.
running() { [ -r "/proc/$1/stat" ] && ! grep -q ') Z ' "/proc/$1/stat" 2>/dev/null; }

stop_log() {
    [ -n "$LOG_PIDS" ] || return 0
    exec >&3 2>&4
    # A service that apk restarted can hold the pipe open, so don't wait forever.
    for _pid in $LOG_PIDS; do
        _tries=0
        while running "$_pid" && [ "$_tries" -lt 20 ]; do
            sleep 0.1
            _tries=$((_tries + 1))
        done
        kill -9 "$_pid" 2>/dev/null || true
    done
    LOG_PIDS=
    printf '===== alpine-upgrade ended %s, exit status %s =====\n' "$(date)" "$1" >>"$LOG_FILE"
}

# Let queued output reach the terminal before another program draws on it.
settle() { sleep 0.5; }

# --- Cleanup ------------------------------------------------------------------

# Undo the repository change if nothing has been upgraded yet.
cleanup() {
    rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if apk info -e "$MERGE_PKG" >/dev/null 2>&1; then
        apk del -q "$MERGE_PKG" || true
    fi
    case "$STAGE" in
        repos)
            cat "$BACKUP_FILE" >"$REPO_FILE"
            echo
            info "The release was not upgraded. Restored $REPO_FILE."
            ;;
        upgrade)
            warn "The upgrade did not finish, so packages may be a mix of releases." \
                "Do not reboot. Fix the error above, then run: apk upgrade --available" \
                "If this system boots with GRUB, also run grub-install before you reboot."
            ;;
        review)
            warn "The upgrade finished, but the configuration review did not." \
                "To continue the review, run this script again."
            boot_notice
            ;;
    esac
    if [ -n "$LOG_PIDS" ]; then
        echo
        info "Full log: $LOG_FILE"
    fi
    stop_log "$rc"
    [ -z "$WORK" ] || rm -rf "$WORK"
    exit "$rc"
}

# --- Checks -------------------------------------------------------------------

check_system() {
    [ -f /etc/alpine-release ] || die "/etc/alpine-release not found. This is not Alpine Linux."
    [ "$(id -u)" -eq 0 ] || die "run this script as root."

    _root_fs=$(awk '$2 == "/" { t = $3 } END { print t }' /proc/mounts)
    case "$_root_fs" in
        tmpfs|ramfs)
            die "this is a diskless or data mode install, which also needs new boot media.
See https://wiki.alpinelinux.org/wiki/Upgrading_Alpine_Linux_to_a_new_release_branch" ;;
    esac
    if awk '$2 == "/usr" { found = 1 } END { exit !found }' /proc/mounts; then
        die "/usr is a separate filesystem, which Alpine does not support. Read the release notes and upgrade manually."
    fi

    CURRENT_FULL=$(cat /etc/alpine-release)
    case "$CURRENT_FULL" in
        *_*) die "$CURRENT_FULL is an edge or pre-release version." ;;
        [0-9]*.[0-9]*.[0-9]*) ;;
        *) die "unrecognized version: $CURRENT_FULL" ;;
    esac
    CURRENT_BRANCH=v${CURRENT_FULL%.*}
}

# Use the release metadata instead of the directory listing, because branch
# directories appear on the mirrors weeks before the release.
find_latest() {
    _arch=$(apk --print-arch)
    # Don't pipe wget into awk. awk stops early, and in sessions that ignore
    # SIGPIPE, wget then prints "write error: Broken pipe".
    wget -qO "$WORK/releases" "$RELEASES_URL/$_arch/latest-releases.yaml" ||
        die "could not download the Alpine release list for $_arch."
    LATEST_FULL=$(awk '$1 == "version:" { print $2; exit }' "$WORK/releases")
    echo "$LATEST_FULL" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' ||
        die "could not determine the latest Alpine release for $_arch."
    LATEST_BRANCH=v${LATEST_FULL%.*}
}

# v3.25 -> 3025, so that branches compare as integers.
branch_number() {
    _v=${1#v}
    echo $(( ${_v%%.*} * 1000 + ${_v#*.} ))
}

# Write the new repository list to $WORK/repositories, and check that it is
# consistent. Handles both ".../v3.24/main" and ".../v3.24 main community".
prepare_repositories() {
    if grep -Eqs '^[^#]*/(v[0-9]+\.[0-9]+|edge|latest-stable)(/|[[:space:]]|$)' /etc/apk/repositories.d/*.list; then
        die "/etc/apk/repositories.d has release-specific repositories. Update them manually."
    fi
    _old=$(echo "$CURRENT_BRANCH" | sed 's/\./\\./g')
    sed -E "s#/$_old(/|[[:space:]]|\$)#/$LATEST_BRANCH\\1#g" "$REPO_FILE" >"$WORK/repositories"

    # Active, untagged lines. Tagged lines, such as "@edge ...", are opt-in per package.
    _active=$(grep -Ev '^[[:space:]]*(#|$|@|v[23][[:space:]]+@)' "$WORK/repositories" || true)
    echo "$_active" | grep -Eq "/($LATEST_BRANCH|latest-stable)(/|[[:space:]]|\$)" ||
        die "$REPO_FILE has no active $CURRENT_BRANCH repositories. Fix it, then try again."
    _mixed=$(echo "$_active" | grep -E '/(v[0-9]+\.[0-9]+|edge)(/|[[:space:]]|$)' |
        grep -Ev "/$LATEST_BRANCH(/|[[:space:]]|\$)" || true)
    [ -z "$_mixed" ] || die "$REPO_FILE mixes releases. Fix these lines, then try again:
$_mixed"
}

backup_warning() {
    warn "This script comes with no guarantee." \
        "An upgrade can break services or leave the system unbootable." \
        "First make a full backup or snapshot that you know how to restore."
}

boot_notice() {
    apk info -e grub >/dev/null 2>&1 || return 0
    warn "Reinstall GRUB before you reboot, or the system might not boot." \
        "Check these commands against your disk layout:"
    echo
    if [ -d /sys/firmware/efi ]; then
        _efi=$(awk '$2 ~ /^\/boot/ && $3 ~ /fat|msdos/ { print $2; exit }' /proc/mounts)
        _efi=${_efi:-/boot}
        info "  grub-install --efi-directory=$_efi --bootloader-id=alpine" \
            "  grub-install --efi-directory=$_efi --removable"
    else
        info "  grub-install /dev/XXX    # The boot disk, not a partition"
    fi
}

# --- Simulation ---------------------------------------------------------------

# Print "Action package" for each change in the simulation output.
changes() {
    sed -nE 's/^\( *[0-9]+\/[0-9]+\) ([A-Z][a-z]+) ([^ ]+) .*/\1 \2/p' "$WORK/simulation"
}

simulate() {
    if ! apk upgrade --no-self-upgrade --available --simulate >"$WORK/simulation" 2>&1; then
        cat "$WORK/simulation"
        die "the simulated upgrade failed."
    fi
    cat "$WORK/simulation" >"$WORK/log"
    changes >"$WORK/changes"
    awk '{ n[$1]++ } END { for (a in n) printf "    %-12s %d packages\n", a, n[a] }' "$WORK/changes" | sort
    _removed=$(awk '$1 == "Purging" { print "  " $2 }' "$WORK/changes")
    if [ -n "$_removed" ]; then
        echo
        info "Packages to be removed:"
        echo "$_removed" | indent
    fi
    echo
    info "The log has the full list of changes."
}

# List installed packages that the upgrade leaves on a version that the new
# release does not have.
left_behind() {
    # shellcheck disable=SC2046 # Package names never contain spaces.
    apk policy $(apk info 2>/dev/null) >"$WORK/policy" 2>/dev/null || return 1
    awk '
        function report() {
            if (name != "" && installed != "" && !(installed in available) && !(name in changed))
                printf "  %s %s (%s)\n", name, installed, other == "" ? "not in the new release" : "held back from " other
        }
        pass == 1 { changed[$2]; next }
        /^[^ ].* policy:$/ {
            report()
            name = $1; installed = other = ""; split("", available)
            next
        }
        /^  [^ ]/ { version = $1; sub(/:$/, "", version); next }
        /lib\/apk\/db\/installed/ { installed = version; next }
        /^    / && !/etc\/apk\/cache/ { available[version]; other = version }
        END { report() }
    ' pass=1 "$WORK/changes" pass=2 "$WORK/policy"
}

# List enabled services whose startup script the upgrade removes.
lost_services() {
    # shellcheck disable=SC2013 # Package names never contain spaces.
    for _pkg in $(awk '$1 == "Purging" { print $2 }' "$WORK/changes"); do
        for _svc in $(apk info -qL "$_pkg" 2>/dev/null | sed -n 's#^/*etc/init\.d/##p'); do
            for _link in /etc/runlevels/*/"$_svc"; do
                [ ! -L "$_link" ] || echo "  $_svc (from $_pkg)"
            done
        done
    done
}

package_warnings() {
    _left=$(left_behind) || die "could not check for left-behind packages."
    if [ -n "$_left" ]; then
        warn "These packages will stay on an old version." \
            "They might stop working. Packages that aren't in the new release also" \
            "get no more security updates."
        echo
        echo "$_left" | indent
    fi
    _lost=$(lost_services)
    if [ -n "$_lost" ]; then
        warn "The upgrade removes the startup script of these enabled services." \
            "They won't start after a reboot unless another package replaces the script."
        echo
        echo "$_lost" | indent
    fi
}

# --- Configuration review -----------------------------------------------------

# Ask what to do with each new default configuration file (*.apk-new).
review_configs() {
    find /etc -name '*.apk-new' >"$WORK/configs" 2>/dev/null || true
    [ -s "$WORK/configs" ] || return 0
    step "New default configuration files"
    info "Your own versions of these files are still in use:"
    echo
    sed 's/^/      /; s/\.apk-new$//' "$WORK/configs"
    if ! confirm "Review the new versions now?"; then
        info "To review them later, run this script again."
        return 0
    fi
    while IFS= read -r _new; do
        review_config "${_new%.apk-new}" "$_new"
    done <"$WORK/configs"
    if [ -n "$CONFIG_BACKUP" ]; then
        echo
        info "Your original files are in $CONFIG_BACKUP."
    fi
}

review_config() {
    _mine=$1
    _new=$2
    step "$_mine"
    if [ ! -f "$_mine" ]; then
        info "You removed this file. Skipped."
        return 0
    fi
    if cmp -s "$_mine" "$_new"; then
        rm -f "$_new"
        info "No differences."
        return 0
    fi
    _merge="[m]erge, "
    ! command -v vimdiff >/dev/null || _merge="[m]erge, [v]imdiff, "
    case "$_mine" in
        /etc/passwd|/etc/shadow|/etc/group|/etc/gshadow)
            # The defaults have no local accounts and an empty root password.
            info "This file holds your accounts, so it can't be replaced or merged here."
            _choices="[k]eep mine, [l]ater?" ;;
        /etc/fstab|/etc/hosts|/etc/hostname|/etc/inittab|/etc/default/grub|\
        /etc/mkinitfs/mkinitfs.conf|/etc/update-extlinux.conf)
            info "This file is specific to this system, so it can't be replaced outright."
            _choices="[k]eep mine, ${_merge}[l]ater?" ;;
        *)
            _choices="[k]eep mine, ${_merge}[u]se new, [l]ater?" ;;
    esac
    case "$_choices" in
        *"[m]erge"*) echo; show_diff "$_mine" "$_new" ;;
    esac
    echo
    while :; do
        ask "$_choices"
        case "$REPLY:$_choices" in
            k:*) rm -f "$_new"; info "Kept your file."; return 0 ;;
            l:*) info "Left both files in place."; return 0 ;;
            u:*"[u]se"*) save_config "$_new"; return 0 ;;
            m:*"[m]erge"*) if merge_with_sdiff && save_merged; then return 0; fi ;;
            v:*"[v]imdiff"*) if merge_with_vimdiff && save_merged; then return 0; fi ;;
        esac
    done
}

# Merge $_mine and $_new into $WORK/merged, one change at a time.
merge_with_sdiff() {
    if ! command -v sdiff >/dev/null; then
        info "Temporarily installing diffutils..."
        apk add -q -t "$MERGE_PKG" diffutils || { info "Can't merge without diffutils."; return 1; }
    fi
    echo
    info "Your version is on the left, the new default is on the right." \
        "For each change, type:" \
        "  l   keep the left side" \
        "  r   use the right side" \
        "  eb  edit both" \
        "  q   cancel"
    echo
    settle
    _rc=0
    rm -f "$WORK/merged"
    EDITOR=${EDITOR:-vi} sdiff -s -o "$WORK/merged" "$_mine" "$_new" </dev/tty >/dev/tty 2>&1 || _rc=$?
    if [ "$_rc" -gt 1 ] || [ ! -f "$WORK/merged" ]; then
        info "Merge cancelled."
        return 1
    fi
}

# Merge $_mine and $_new into $WORK/merged, side by side in Vim.
merge_with_vimdiff() {
    echo
    info "Your version is on the left, the new default is on the right." \
        "In Vim, type:" \
        "  ]c    go to the next change" \
        "  do    use the right side for this change" \
        "  :wqa  finish" \
        "  :cq   cancel"
    echo
    ask "Press Enter to open Vim:"
    cp "$_mine" "$WORK/merged"
    cp "$_new" "$WORK/new"
    settle
    if ! vimdiff "$WORK/merged" "$WORK/new" </dev/tty >/dev/tty 2>&1; then
        info "Merge cancelled."
        return 1
    fi
}

# Show the merged file's changes, and ask whether to save it.
save_merged() {
    echo
    if cmp -s "$_mine" "$WORK/merged"; then
        info "The merged file is the same as yours."
    else
        info "Changes to your file:"
        echo
        show_diff "$_mine" "$WORK/merged"
    fi
    confirm "Save the result?" || return 1
    save_config "$WORK/merged"
}

# Back up $_mine, then replace its contents with $1. Keeps its owner and mode.
save_config() {
    if ! cmp -s "$1" "$_mine"; then
        CONFIG_BACKUP=${CONFIG_BACKUP:-/root/config-backup.$(date +%Y%m%d%H%M%S)}
        (umask 077; mkdir -p "$CONFIG_BACKUP${_mine%/*}") || die "could not create $CONFIG_BACKUP."
        cp -p "$_mine" "$CONFIG_BACKUP$_mine" || die "could not back up $_mine."
        cat "$1" >"$_mine" || die "could not write $_mine. The original is in $CONFIG_BACKUP."
        case "$_mine" in
            /etc/mkinitfs/mkinitfs.conf)
                # Without a version, mkinitfs uses the running kernel, which is now gone.
                info "Before you reboot, run:"
                for _release in /usr/share/kernel/*/kernel.release; do
                    [ ! -f "$_release" ] || info "  mkinitfs $(cat "$_release")"
                done ;;
            /etc/update-extlinux.conf)
                info "Before you reboot, run:" "  update-extlinux" ;;
            /etc/default/grub)
                info "Before you reboot, run:" "  grub-mkconfig -o /boot/grub/grub.cfg" ;;
        esac
    fi
    rm -f "$_new"
    info "Saved $_mine."
}

# --- Main ---------------------------------------------------------------------

# Install package updates without changing the release.
update_only() {
    info "This system is already on the latest stable release."
    backup_warning
    if confirm "Install the available package updates?"; then
        step "Updating packages"
        apk update
        apk upgrade
    fi
    review_configs
}

offer_vimdiff() {
    ! command -v vimdiff >/dev/null || return 0
    step "Optional: vimdiff"
    info "vimdiff lets you merge configuration files side by side after the upgrade." \
        "The vimdiff package and Vim stay installed."
    if confirm "Install vimdiff?"; then
        apk add -U vimdiff || info "Could not install vimdiff. You can still merge files without it."
    fi
}

upgrade_release() {
    [ "$(branch_number "$CURRENT_BRANCH")" -lt "$(branch_number "$LATEST_BRANCH")" ] ||
        die "the installed release is newer than the latest stable release."
    prepare_repositories

    step "Planned repositories"
    indent <"$WORK/repositories"
    echo
    info "Read the notes for every release after $CURRENT_BRANCH:" \
        "https://alpinelinux.org/releases/"
    backup_warning
    confirm "Upgrade from $CURRENT_BRANCH to $LATEST_BRANCH?" || { info "Cancelled."; return 0; }
    offer_vimdiff

    # Systems last updated before late 2021 don't have the current signing keys.
    step "Refreshing Alpine's signing keys"
    apk fix -U -u alpine-keys || info "Could not refresh the keys. Continuing with the installed ones."

    # Until the upgrade starts, any failure restores the old repository file.
    step "Switching repositories to $LATEST_BRANCH"
    BACKUP_FILE=$REPO_FILE.bak.$(date +%Y%m%d%H%M%S)
    cp -p "$REPO_FILE" "$BACKUP_FILE"
    STAGE=repos
    cat "$WORK/repositories" >"$REPO_FILE"
    apk update || die "could not read the $LATEST_BRANCH repositories.
If you see UNTRUSTED signature, this release is too old for a direct upgrade.
Upgrade to v3.12 first, then run this script again."

    step "Simulating the upgrade"
    simulate
    package_warnings
    confirm "Apply these changes?" || { info "Cancelled."; return 0; }

    # apk upgrades apk-tools first, then continues with the new version.
    step "Upgrading packages"
    STAGE=upgrade
    apk upgrade --available
    sync
    STAGE=finished

    _new_full=$(cat /etc/alpine-release)
    case "$_new_full" in
        "${LATEST_BRANCH#v}".*) ;;
        *) die "expected a $LATEST_BRANCH release, but found $_new_full. Check the output above before you reboot." ;;
    esac
    success "Upgraded from $CURRENT_FULL to $_new_full"
    info "Previous repositories: $BACKUP_FILE"

    STAGE=review
    review_configs
    STAGE=finished

    boot_notice
    step "Next step"
    info "When you're ready, reboot to load the new kernel and services: reboot"
}

main() {
    setup_colors
    trap cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    check_system
    WORK=$(mktemp -d)
    start_log

    printf '%sAlpine Upgrade%s\n' "$BOLD" "$RESET"
    step "Checking releases"
    field Installed "$CURRENT_FULL ($CURRENT_BRANCH)"
    find_latest
    field Latest "$LATEST_FULL ($LATEST_BRANCH)"
    field Log "$LOG_FILE"

    if [ "$CURRENT_BRANCH" = "$LATEST_BRANCH" ]; then
        update_only
    else
        upgrade_release
    fi
}

# With "wget | sh", stdin is this script, so keep it away from other commands.
main "$@" </dev/null
