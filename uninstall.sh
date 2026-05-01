#!/usr/bin/env bash
# Stop and remove alloy_host_agent. Use --purge to also remove the alloy
# binary, /etc/alloy, and /var/lib/alloy/data.

set -euo pipefail

PURGE=0
for arg in "$@"; do
    case $arg in
        --purge) PURGE=1 ;;
        *)       echo "unknown arg: $arg" >&2; exit 1 ;;
    esac
done

if [[ $EUID -ne 0 ]]; then
    echo "This script needs root. Run with sudo: sudo $0 [--purge]" >&2
    exit 1
fi

echo "Stopping alloy.service..."
systemctl disable --now alloy 2>/dev/null || true

# Restore the original packaged unit if we backed it up during install.
if [[ -f /etc/systemd/system/alloy.service.dist ]]; then
    mv /etc/systemd/system/alloy.service.dist /etc/systemd/system/alloy.service
    echo "Restored package's alloy.service from backup."
else
    rm -f /etc/systemd/system/alloy.service
fi
systemctl daemon-reload

if [[ $PURGE -eq 1 ]]; then
    echo "Purging alloy binary, config, and data..."
    if command -v apt-get >/dev/null 2>&1; then
        apt-get purge -y -qq alloy 2>/dev/null || true
    elif command -v dnf >/dev/null 2>&1; then
        dnf remove -y alloy 2>/dev/null || true
    elif command -v yum >/dev/null 2>&1; then
        yum remove -y alloy 2>/dev/null || true
    fi
    rm -rf /etc/alloy /var/lib/alloy /etc/default/alloy
    userdel alloy 2>/dev/null || true
    echo "Purged."
else
    echo "Soft uninstall — alloy binary and config preserved."
    echo "  Use 'sudo $0 --purge' to remove everything."
fi
