#!/usr/bin/env bash
# Docker publishes ports around the host firewall. A plugin may only publish
# a port on a loopback or private address; reach it publicly through Caddy.

# compose_check_ports COMPOSE_FILE [ENV_FILE]
# Fails (naming the service and port) if a published port is not bound to a
# loopback or private host address.
compose_check_ports() {
    local env_file="${2:-}" args=(-f "$1")
    [[ -z "${env_file}" ]] || args=(--env-file "${env_file}" "${args[@]}")
    docker compose "${args[@]}" config --format json | python3 -I -c '
import ipaddress, json, sys
bad = []
for name, svc in (json.load(sys.stdin).get("services") or {}).items():
    for port in svc.get("ports") or []:
        if "published" not in port:
            continue
        host = port.get("host_ip", "")
        try:
            ip = ipaddress.ip_address(host)
            # 0.0.0.0 and :: count as "private" in Python but mean every interface
            ok = not ip.is_unspecified and (ip.is_loopback or ip.is_private)
        except ValueError:
            ok = False
        if not ok:
            bad.append("%s: port %s is published on %s" % (name, port["published"], host or "all interfaces"))
if bad:
    print("\n".join(bad), file=sys.stderr)
    sys.exit(1)
'
}
