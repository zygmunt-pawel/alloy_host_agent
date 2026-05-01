#!/usr/bin/env bash
# Install Grafana Alloy with the alloy_host_agent pre-configured config.
# Tested on Debian/Ubuntu and RHEL/Fedora. For other distros, install alloy
# manually (see https://grafana.com/docs/alloy/latest/set-up/install/) and
# then re-run this script — it will skip the binary install and only place
# the config + env file + systemd unit.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ $EUID -ne 0 ]]; then
    echo "This script needs root (it writes to /etc and /var/lib)." >&2
    echo "Run with sudo: sudo $0" >&2
    exit 1
fi

# ---------- 1. Install alloy ------------------------------------------------

if command -v alloy >/dev/null 2>&1; then
    echo "alloy already installed: $(alloy --version 2>&1 | head -1)"
elif command -v apt-get >/dev/null 2>&1; then
    echo "Installing alloy from Grafana apt repo..."
    apt-get install -y -qq curl gnupg apt-transport-https
    mkdir -p /etc/apt/keyrings
    curl -fsSL https://apt.grafana.com/gpg.key \
        | gpg --dearmor --yes -o /etc/apt/keyrings/grafana.gpg
    echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" \
        > /etc/apt/sources.list.d/grafana.list
    apt-get update -qq
    apt-get install -y -qq alloy
elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
    YUM=$(command -v dnf || command -v yum)
    echo "Installing alloy from Grafana yum repo..."
    cat >/etc/yum.repos.d/grafana.repo <<'EOF'
[grafana]
name=grafana
baseurl=https://rpm.grafana.com
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=https://rpm.grafana.com/gpg.key
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
EOF
    $YUM install -y alloy
else
    echo "ERROR: unsupported distro (no apt-get, dnf, or yum found)." >&2
    echo "Install alloy manually first:" >&2
    echo "  https://grafana.com/docs/alloy/latest/set-up/install/" >&2
    exit 1
fi

# ---------- 2. Place config files ------------------------------------------

install -d -m 755 /etc/alloy
install -m 644 "$REPO_DIR/config.alloy" /etc/alloy/config.alloy

# Don't overwrite an existing /etc/default/alloy — user may have customized it.
if [[ ! -f /etc/default/alloy ]]; then
    install -m 644 "$REPO_DIR/alloy.env.example" /etc/default/alloy
    echo "NOTE: /etc/default/alloy created from alloy.env.example."
    echo "      Edit it to point at your LGTMP stack:"
    echo "        sudo \$EDITOR /etc/default/alloy"
else
    echo "Existing /etc/default/alloy found — leaving it alone."
fi

# Replace systemd unit with ours (controls user, EnvironmentFile, hardening).
# Keep a backup of whatever the package shipped.
if [[ -f /etc/systemd/system/alloy.service && ! -f /etc/systemd/system/alloy.service.dist ]]; then
    cp /etc/systemd/system/alloy.service /etc/systemd/system/alloy.service.dist
fi
install -m 644 "$REPO_DIR/alloy.service" /etc/systemd/system/alloy.service

# ---------- 3. Create alloy user and grant docker access -------------------

if ! id alloy >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin alloy
fi
install -d -o alloy -g alloy -m 755 /var/lib/alloy/data

if getent group docker >/dev/null 2>&1; then
    usermod -aG docker alloy
    echo "Added alloy user to docker group (for cAdvisor exporter)."
else
    echo "NOTE: docker group not found. cAdvisor exporter will produce no"
    echo "      data. Comment out the prometheus.exporter.cadvisor block in"
    echo "      /etc/alloy/config.alloy if you don't run docker on this host."
fi

# ---------- 4. Reload + start ----------------------------------------------

systemctl daemon-reload
systemctl enable --now alloy

echo
echo "alloy_host_agent installed."
echo
echo "Status:        sudo systemctl status alloy"
echo "Logs:          sudo journalctl -u alloy -f"
echo "Config:        /etc/alloy/config.alloy"
echo "Env vars:      /etc/default/alloy"
echo "Local UI:      http://127.0.0.1:12345"
echo
echo "Don't forget to set REMOTE_PROMETHEUS_URL and REMOTE_OTLP_ENDPOINT in"
echo "/etc/default/alloy and restart: sudo systemctl restart alloy"
