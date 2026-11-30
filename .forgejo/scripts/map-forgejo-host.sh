#!/usr/bin/env bash
# Make Forgejo's public hostname resolvable inside Docker job containers.
#
# Forgejo signs artifact upload URLs with ROOT_URL (for example
# http://pi5:3000/), while the runner reaches Forgejo through its configured
# IP. Docker containers do not inherit the host's Pi-hole/hosts entry for that
# public hostname, so upload-artifact fails at blob upload with ENOTFOUND.
# Map the public host to the container's default gateway (the Docker host),
# but only when DNS does not already resolve it.
set -euo pipefail

server_url="${GITHUB_SERVER_URL:-}"
test -n "$server_url" || { echo "GITHUB_SERVER_URL is not set" >&2; exit 1; }

server="${server_url#*://}"
server="${server%%/*}"
server_host="${server%%:*}"
# The act images have no `ip`/`route` command; /proc/net/route stores the
# default gateway as a little-endian IPv4 hex value (e.g. 010011AC = 172.17.0.1).
gateway_hex="$(awk '$2 == "00000000" { print $3; exit }' /proc/net/route)"
test -n "$gateway_hex" || { echo "no IPv4 default gateway" >&2; exit 1; }
gateway="$(printf '%d.%d.%d.%d\n' \
    "0x${gateway_hex:6:2}" "0x${gateway_hex:4:2}" \
    "0x${gateway_hex:2:2}" "0x${gateway_hex:0:2}")"

resolve_or_map() {
    local host="$1"
    if getent ahostsv4 "$host" >/dev/null 2>&1; then
        echo "Forgejo host $host already resolves"
        return
    fi
    printf '%s %s\n' "$gateway" "$host" >> /etc/hosts
    echo "Forgejo host $host -> Docker gateway $gateway"
}

# The runner's API URL can itself use an IP literal, in which case this is a
# no-op. It matters when it uses the same public hostname as ROOT_URL.
resolve_or_map "$server_host"

# ROOT_URL is exposed as appUrl in Forgejo's root page even before sign-in.
# Artifact upload URLs are signed with that host, not necessarily the runner's
# API URL, so discover and map it too.
page="$(curl -fsSL "${server_url%/}/")"
app_url="$(printf '%s\n' "$page" |
    sed -n "s/.*appUrl: '\([^']*\)'.*/\1/p" |
    sed -n '1{s|\\/|/|g;p}')"
app_url="${app_url%%$'\n'*}"
test -n "$app_url" || { echo "could not find Forgejo appUrl" >&2; exit 1; }

app="${app_url#*://}"
app="${app%%/*}"
app_host="${app%%:*}"
test -n "$app_host" || { echo "could not parse Forgejo appUrl host" >&2; exit 1; }
resolve_or_map "$app_host"

# Fail here, with a useful message, if the mapped host still cannot reach
# Forgejo; the upload action would otherwise fail later with a bare ENOTFOUND.
curl -fsS --max-time 10 -o /dev/null "$app_url"
echo "Forgejo appUrl reachable: $app_url"
