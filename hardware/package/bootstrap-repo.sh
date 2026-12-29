#!/bin/bash
# Bootstrap script to configure Ubuntu server to use Quotient APT repository
# This script should be run once on each server that needs automatic updates
#
# Usage:
#   curl -fsSL https://...bootstrap-repo.sh | sudo bash                               # stable (default)
#   curl -fsSL https://...bootstrap-repo.sh | sudo QUOTIENT_CHANNEL=dev bash          # dev channel
#   curl -fsSL https://...bootstrap-repo.sh | sudo QUOTIENT_INSTALL_HTTP_PORT=9191 bash
#
# Supported channels: dev, preview, stable
#
# Install settings (ecosystem #287, #273), written to /etc/quotient/install.conf
# before the package installs. There is one install mode; these are the only
# choices:
#   QUOTIENT_INSTALL_HTTP_PORT=auto|80|9191-32767
#   QUOTIENT_INSTALL_SAMBA=off|include   (off by default; include installs Samba
#                                         first if it is missing)
#   QUOTIENT_INSTALL_FIREWALL=auto|on|off (on turns ufw on; SSH stays open)
#   QUOTIENT_INSTALL_AUTO_UPDATE=on|off  (Quotient's own updates)
#   QUOTIENT_INSTALL_OS_UPDATES=leave|security|all  (Ubuntu's updates)
#   QUOTIENT_INSTALL_OS_RESTART=leave|auto  (auto restarts around 4 AM New York
#                                         time when an update needs it)
#   QUOTIENT_INSTALL_DESKTOP_SHORTCUT=on|off  (on by default: on a computer with
#                                         a desktop, a Quotient launcher on the
#                                         desktop and in the app menu of the
#                                         user running sudo)
# Quotient never changes SSH or the computer name, and never installs Docker.
# Change the settings later with: sudo quotient configure
#
# Once Quotient is installed, and when there is a terminal, this asks whether the
# computer is only for Quotient (ecosystem#709). To answer up front:
#   QUOTIENT_INSTALL_DEDICATED=yes|no    yes: os_updates=all, os_restart=auto and
#                                         firewall=on. no: leave them alone.
# DEBIAN_FRONTEND=noninteractive leaves them alone without asking.

set -e

# apt's messages are searched below, so ask for them in English. Some programs
# read LANGUAGE before LC_ALL.
export LC_ALL=C.UTF-8 LANGUAGE=

# Configuration - Hardcoded for quotient-research/quotient-server-tools
GITHUB_ORG="quotient-research"
REPO_NAME="quotient-server-tools"

# Channel selection: defaults to stable for production
CHANNEL="${QUOTIENT_CHANNEL:-stable}"

case "$CHANNEL" in
    dev|preview|stable) ;;
    *)
        echo "❌ Invalid channel: $CHANNEL (must be dev, preview, or stable)"
        exit 1
        ;;
esac

# Validate install settings before touching the system. The package's
# install-profile.sh validates again; this only fails fast on typos.
INSTALL_CONF="/etc/quotient/install.conf"
INSTALL_SETTINGS=""
# One answer for three settings. A setting that is given itself wins.
case "${QUOTIENT_INSTALL_DEDICATED:-}" in
    "") ;;
    yes) : "${QUOTIENT_INSTALL_OS_UPDATES:=all}" "${QUOTIENT_INSTALL_OS_RESTART:=auto}" "${QUOTIENT_INSTALL_FIREWALL:=on}" ;;
    no)  : "${QUOTIENT_INSTALL_OS_UPDATES:=leave}" "${QUOTIENT_INSTALL_OS_RESTART:=leave}" ;;
    *) echo "❌ Invalid QUOTIENT_INSTALL_DEDICATED=$QUOTIENT_INSTALL_DEDICATED (yes or no)"; exit 1 ;;
esac
for KEY in http_port samba firewall auto_update os_updates os_restart desktop_shortcut; do
    VAR="QUOTIENT_INSTALL_$(echo "$KEY" | tr '[:lower:]' '[:upper:]')"
    VALUE="${!VAR:-}"
    [ -n "$VALUE" ] || continue
    case "$KEY=$VALUE" in
        http_port=auto|samba=include|samba=off|firewall=auto|firewall=on|firewall=off|auto_update=on|auto_update=off|desktop_shortcut=on|desktop_shortcut=off) ;;
        os_updates=leave|os_updates=security|os_updates=all|os_restart=leave|os_restart=auto) ;;
        http_port=*)
            # 80 is the ingress host port; any other port is a NodePort (9191-32767).
            if ! echo "$VALUE" | grep -Eq '^[1-9][0-9]{1,4}$' || \
               { [ "$VALUE" != 80 ] && { [ "$VALUE" -lt 9191 ] || [ "$VALUE" -gt 32767 ]; }; }; then
                echo "❌ Invalid $VAR=$VALUE (auto, 80, or a port from 9191 to 32767)"; exit 1
            fi ;;
        samba=*) echo "❌ Invalid $VAR=$VALUE (include or off)"; exit 1 ;;
        firewall=*) echo "❌ Invalid $VAR=$VALUE (auto, on or off)"; exit 1 ;;
        os_updates=*) echo "❌ Invalid $VAR=$VALUE (leave, security or all)"; exit 1 ;;
        os_restart=*) echo "❌ Invalid $VAR=$VALUE (leave or auto)"; exit 1 ;;
        *) echo "❌ Invalid $VAR=$VALUE (on or off)"; exit 1 ;;
    esac
    INSTALL_SETTINGS="$INSTALL_SETTINGS $KEY=$VALUE"
done

REPO_URL="https://${GITHUB_ORG}.github.io/${REPO_NAME}/apt-repo"
KEY_URL="${REPO_URL}/repo.gpg"
SUPPORT_EMAIL="support@quotientsoft.com"

# apt_failed WHAT OUTPUT: stop with what went wrong, apt's own errors and what to
# do about them. This script is the first thing a new person runs.
apt_failed() {
    local errors
    # The lines apt, dpkg and our preinst mark as errors, with the indented ones that explain them.
    errors=$(echo "$2" | awk '/^(❌|(E|W|Err|dpkg):)/ { on = 1; print; next } on && /^ / { print; next } { on = 0 }' | tail -n 10)
    [ -n "$errors" ] || errors=$(echo "$2" | tail -n 10)
    echo "❌ $1"
    echo "$errors" | sed 's/^/   /'
    echo ""
    echo "What to do:"
    case "$errors" in
        *"get lock"*|*"acquire the dpkg"*|*"lock directory"*)
            echo "  Another program is installing or updating software, often Ubuntu's own automatic updates."
            echo "  Wait a few minutes, then run the same command again." ;;
        *"is too old for this update"*)
            echo "  Run the commands above, not this one again. After that your Mainframe updates itself." ;;
        *"dpkg was interrupted"*)
            echo "  An earlier installation on this computer was interrupted. Finish it, then run the same command again:"
            echo "    sudo dpkg --configure -a" ;;
        *"enough free space"*|*"No space left"*)
            echo "  The disk is full. Free some space, then run the same command again." ;;
        *"Could not resolve"*|*"emporary failure"*|*"Could not connect"*|*"onnection "*|*"Failed to fetch"*)
            echo "  This computer could not reach the address above. Check its internet connection, then run the same command again."
            echo "  If the address isn't one of Quotient's, the problem is in a package source you added: fix or remove it in /etc/apt/sources.list.d." ;;
        *)
            echo "  Fix the error above, then run the same command again."
            echo "  If you can't, send this output to ${SUPPORT_EMAIL}." ;;
    esac
    exit 1
}

echo "=== Setting up Quotient APT Repository ==="
echo "Repository URL: $REPO_URL"
echo "Channel: $CHANNEL"
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "❌ This script must run as root. Put sudo before bash, as in: curl … | sudo bash"
    exit 1
fi

echo "Installing required tools..."
# A failing command substitution ends a `set -e` script on its own line, so each
# one below hands its failure to `||`.
APT_OUTPUT=$(apt-get update -qq 2>&1) || apt_failed "Could not refresh this computer's package lists" "$APT_OUTPUT"
apt-get install -y -qq -o DPkg::Lock::Timeout=120 curl gpg apt-transport-https >/dev/null 2>&1 || true
for TOOL in curl gpg; do
    if ! command -v "$TOOL" >/dev/null 2>&1; then
        echo "❌ $TOOL is missing and could not be installed. Run: sudo apt-get install -y $TOOL"
        echo "   Then run the same command again."
        exit 1
    fi
done

# Download the repository signing key and check it is the one we publish
# (ecosystem #273). There is no unsigned fallback: a key that fails the check
# stops the install instead of trusting the repository blindly.
# Update QUOTIENT_REPO_KEY_FINGERPRINT when the signing key is rotated.
QUOTIENT_REPO_KEY_FINGERPRINT="AE772CBCB3BC29B247A794256781AAC9BFEA7E51"
echo "Downloading and verifying the repository signing key..."
KEY_TMP=$(mktemp)
if ! curl -fsSL "$KEY_URL" -o "$KEY_TMP"; then
    echo "❌ Could not download the repository signing key from $KEY_URL"
    echo "   Check this computer's internet connection, then run the same command again."
    rm -f "$KEY_TMP"; exit 1
fi
KEY_FPR=$(gpg --show-keys --with-colons "$KEY_TMP" 2>/dev/null | awk -F: '/^fpr/{print $10; exit}')
if [ "$KEY_FPR" != "$QUOTIENT_REPO_KEY_FINGERPRINT" ]; then
    echo "❌ The repository signing key does not match the expected fingerprint"
    echo "   expected: $QUOTIENT_REPO_KEY_FINGERPRINT"
    echo "   got:      ${KEY_FPR:-not a valid key}"
    echo "   Nothing was installed. Something may have changed the download on its way here. Try again from"
    echo "   another network, and if the message stays, tell ${SUPPORT_EMAIL}."
    rm -f "$KEY_TMP"; exit 1
fi
gpg --dearmor < "$KEY_TMP" > /usr/share/keyrings/quotient.gpg
chmod 644 /usr/share/keyrings/quotient.gpg
rm -f "$KEY_TMP"
echo "✅ Signing key verified ($KEY_FPR)"

echo "Adding repository to APT sources..."
REPO_LINE="deb [signed-by=/usr/share/keyrings/quotient.gpg] ${REPO_URL} ${CHANNEL} main"

echo "$REPO_LINE" > /etc/apt/sources.list.d/quotient.list
echo "✅ Repository added (channel: ${CHANNEL})"

echo "Updating package lists..."
APT_OUTPUT=$(apt-get update -qq 2>&1) || apt_failed "Could not refresh the package lists" "$APT_OUTPUT"
# To apt an unreachable repository is a warning, with exit status 0.
if echo "$APT_OUTPUT" | grep -q "Failed to fetch.*${REPO_NAME}"; then
    apt_failed "Could not reach the Quotient package repository" "$APT_OUTPUT"
fi
echo "✅ Package lists updated"

if ! apt-cache show quotient-server-tools >/dev/null 2>&1; then
    echo "❌ The Quotient package is not in the repository's ${CHANNEL} channel for this computer ($(dpkg --print-architecture 2>/dev/null || uname -m))."
    echo "   Repository: ${REPO_URL}"
    echo ""
    echo "What to do:"
    echo "  Quotient needs a 64-bit Intel or AMD computer (amd64). If this is one, run the same command again in a few"
    echo "  minutes, and if the message stays, send this output to ${SUPPORT_EMAIL}."
    exit 1
fi

# Before the package installs: postinst points the APT source and the update
# schedule at this channel, and first setup reads it.
mkdir -p /etc/quotient
echo "$CHANNEL" > /etc/quotient/channel
echo "✅ Release channel set to: ${CHANNEL}"

# Write install settings where postinst and first-boot configure read them.
if [ -n "$INSTALL_SETTINGS" ]; then
    mkdir -p /etc/quotient
    touch "$INSTALL_CONF"
    for SETTING in $INSTALL_SETTINGS; do
        KEY="${SETTING%%=*}"
        awk -v k="$KEY" -v v="${SETTING#*=}" '
            !done && $0 ~ "^[[:space:]]*#?[[:space:]]*" k "[[:space:]]*=" { print k "=" v; done=1; next }
            $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { next }
            { print }
            END { if (!done) print k "=" v }
        ' "$INSTALL_CONF" > "$INSTALL_CONF.tmp" && mv -f "$INSTALL_CONF.tmp" "$INSTALL_CONF"
    done
    chmod 644 "$INSTALL_CONF"
    echo "✅ Install settings written to $INSTALL_CONF:$INSTALL_SETTINGS"
fi

# File sharing is opt-in (#273 Q3) and Samba is not a package dependency. With
# QUOTIENT_INSTALL_SAMBA=include, install Samba before the package so postinst
# can add the Quotient share, and record that Quotient installed it (uninstall
# removes Samba only then). An existing Samba is used as it is.
if [ "${QUOTIENT_INSTALL_SAMBA:-}" = include ] && [ ! -x /usr/sbin/smbd ]; then
    echo "Installing Samba for file sharing (QUOTIENT_INSTALL_SAMBA=include)..."
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y samba; then
        echo "❌ Could not install Samba. Install it yourself (sudo apt-get install samba) and run the same command again,"
        echo "   or install without file sharing (leave QUOTIENT_INSTALL_SAMBA unset)."
        exit 1
    fi
    mkdir -p /var/lib/quotient/installed
    date -Iseconds > /var/lib/quotient/installed/samba
    echo "✅ Samba installed (recorded in /var/lib/quotient/installed/samba)"
fi

# Ubuntu's own tools for the settings above, before the package: postinst never
# installs packages. Ubuntu usually has both. Without them the rest still works,
# and postinst says what is missing.
install_tool() { # COMMAND PACKAGE
    command -v "$1" >/dev/null 2>&1 && return 0
    echo "Installing $2..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq -o DPkg::Lock::Timeout=120 "$2" >/dev/null 2>&1 \
        || echo "⚠️  Could not install $2"
}
case "$INSTALL_SETTINGS " in *" os_updates=security "*|*" os_updates=all "*) install_tool unattended-upgrade unattended-upgrades ;; esac
case "$INSTALL_SETTINGS " in *" firewall=on "*) install_tool ufw ufw ;; esac

# Install or upgrade quotient-server-tools
# Capture the old package state before apt. The setup link still belongs on a
# repeat run, but the extra first-install guidance does not.
SHOW_REMOTE_NOTE=1
if [ "${DEBIAN_FRONTEND:-}" = noninteractive ] ||
    [ "$(dpkg-query -W -f='${db:Status-Status}' quotient-server-tools 2>/dev/null || true)" = installed ]; then
    SHOW_REMOTE_NOTE=0
fi
echo "Installing quotient-server-tools..."
APT_OUTPUT=$(apt-get install -y -o DPkg::Lock::Timeout=120 quotient-server-tools 2>&1) \
    || apt_failed "Could not install quotient-server-tools" "$APT_OUTPUT"
echo "✅ Quotient server tools installed/upgraded"

# With the newest package installed already, apt didn't run postinst, which applies these.
case "$INSTALL_SETTINGS " in
    *" os_"*|*" firewall=on "*) bash /opt/quotient/firstboot/os-settings.sh apply firewall || true ;;
esac

# postinst sets the schedule by channel, and turns the timer off for auto_update=off.
if systemctl is-enabled quotient-auto-update.timer >/dev/null 2>&1; then
    case "$CHANNEL" in
        dev) SCHEDULE="every 15 minutes" ;;
        preview) SCHEDULE="every hour" ;;
        *) SCHEDULE="every night around 03:00 New York time" ;;
    esac
    echo "✅ Automatic updates are on: Quotient looks for a new version $SCHEDULE"
else
    echo "ℹ️  Automatic updates are off"
fi

# Is this computer only for Quotient (ecosystem#709)? Asked once. Quotient is
# installed by now and sets itself up in the background, so nothing waits for the
# answer. Bash reads this script from its standard input, so the question goes to
# the terminal itself; without one it isn't asked, and nothing changes.
ask_about_this_computer() {
    [ "${DEBIAN_FRONTEND:-}" != noninteractive ] || return 0
    if [ -f /etc/quotient-os-release ] || grep -Eqs '^[[:space:]]*os_updates[[:space:]]*=' "$INSTALL_CONF"; then return 0; fi
    { : < /dev/tty > /dev/tty; } 2>/dev/null || return 0
    # Read what was typed during the installation, so that it answers nothing. Bash
    # has to do it, before quotient: with this script in a pipe, sudo passes the
    # terminal on only when it is used, and then Ubuntu 26.04's sudo-rs wakes bash
    # but not a program bash started, which would hang.
    while read -rs -t 0.3 -n 1000; do :; done < /dev/tty
    quotient configure --computer < /dev/tty > /dev/tty 2>&1 || true
}
ask_about_this_computer

echo ""
# Not a "complete" headline: first setup keeps running after apt returns, and the
# mainframe is set up only once it is claimed.
echo "=== Software installed. Your Mainframe may still be starting. ==="
echo ""
echo "Packages come from: $REPO_URL (channel: ${CHANNEL})"
echo "To update now: sudo systemctl start quotient-auto-update.service"
echo "To check on updates: sudo quotient doctor"
echo "To change the release channel: use the web app's Release channel settings, or run the install"
echo "command again with QUOTIENT_CHANNEL=dev, preview or stable after sudo."

# Setup link (ecosystem #372): apt's output is captured above, so the setup
# link postinst printed isn't shown. While the mainframe is not set up yet,
# end with it here.
if [ -f /var/lib/quotient/setup-code ] && command -v quotient >/dev/null 2>&1; then
    echo ""
    echo "=== Set up your mainframe ==="
    QUOTIENT_SETUP_REMOTE_NOTE="$SHOW_REMOTE_NOTE" quotient setup-code || true
fi
