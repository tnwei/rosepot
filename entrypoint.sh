#!/bin/bash
set -euo pipefail

# Must start as root to apply iptables. Drops to jovyan before exec'ing jupyter.
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: entrypoint must start as root for iptables setup" >&2
    echo "       run the container with --user root and let entrypoint drop privileges" >&2
    exit 1
fi

# Fail fast if no token. We never want to boot with auth off.
if [ -z "${JUPYTER_TOKEN:-}" ]; then
    echo "ERROR: JUPYTER_TOKEN must be set" >&2
    exit 1
fi

# Total egress block via iptables (IPv4) and ip6tables (IPv6).
# No outbound allowed — no DNS, no HTTP, nothing.
# Requires --cap-add=NET_ADMIN at container launch.
if iptables -L >/dev/null 2>&1; then
    # IPv4
    iptables -F OUTPUT
    iptables -P OUTPUT DROP
    iptables -A OUTPUT -o lo -j ACCEPT
    iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
    echo "egress: IPv4 default-deny applied" >&2
else
    echo "ERROR: iptables not available (missing NET_ADMIN?); refusing to start" >&2
    exit 1
fi

if ip6tables -L >/dev/null 2>&1; then
    # IPv6
    ip6tables -F OUTPUT
    ip6tables -P OUTPUT DROP
    ip6tables -A OUTPUT -o lo -j ACCEPT
    ip6tables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
    echo "egress: IPv6 default-deny applied" >&2
else
    echo "egress: ip6tables not available; IPv6 egress NOT locked down (container may lack IPv6)" >&2
    # Non-fatal — some deployments disable IPv6 at the kernel level
fi

# Drop to jovyan and exec jupyter.
# Use plain `su` rather than `su -` so JUPYTER_TOKEN survives the user switch.
exec su jovyan -c "cd /home/jovyan/work && exec /opt/conda/bin/jupyter lab"
