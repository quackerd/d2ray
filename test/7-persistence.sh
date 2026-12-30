#!/bin/sh
# Verify /etc/d2ray persistence, key reuse, and users regeneration across restart.
set -eu

. "$(dirname "$0")/common.sh"

require_docker
require_image

TMP="$(mktemp -d)"
DATA="$TMP/data"
mkdir -p "$DATA"
C="d2ray-persist-$$"

cleanup() {
    remove_container "$C"
    rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

start_it() {
    port="$1"
    "$DOCKER" run -d --name "$C" --network none \
        -e HOST=example.com \
        -e PORT="$port" \
        -e TARGET_HOST=localhost \
        -e TARGET_PORT=443 \
        -e USERS=alice \
        -e LOG_LEVEL=warning \
        -v "$DATA:/etc/d2ray" \
        "$IMAGE" >/dev/null
}

echo "== 8.4 persistence across restart =="
start_it 443
wait_until "first run init completed" 30 logs_have "$C" "Initialization completed."
wait_until "first run xray-ip ready" 30 container_port_open "$C" 1080
wait_until "first run xray ready" 30 container_port_open "$C" 8443

[ -s "$DATA/certs/keys" ] || fail "generated key was not persisted under /etc/d2ray"
[ -f "$DATA/users/alice/link.txt" ] || fail "link was not persisted under /etc/d2ray"
[ -d "$DATA/logs" ] || fail "logs directory was not created under /etc/d2ray"
key_1="$(cat "$DATA/certs/keys")"
public_1="$("$DOCKER" logs "$C" 2>&1 \
    | sed -n 's/^PUBLIC_KEY: //p' | tail -n 1)"
[ -n "$public_1" ] || fail "public key missing from first run logs"
"$DOCKER" exec "$C" grep -Fq "\"privateKey\": \"$key_1\"" /opt/xray/d2ray.json \
    || fail "first run config did not use persisted private key"
"$DOCKER" exec "$C" sh -c \
    'printf stale > /etc/d2ray/users/stale-marker' \
    || fail "could not write stale marker"
pass "first run persisted data"

"$DOCKER" stop -t 10 "$C" >/dev/null
wait_until "first container exited" 20 container_exited "$C"
remove_container "$C"

start_it 8443
wait_until "second run init completed" 30 logs_have "$C" "Initialization completed."
wait_until "second run xray-ip ready" 30 container_port_open "$C" 1080
wait_until "second run xray ready" 30 container_port_open "$C" 8443

[ "$(cat "$DATA/certs/keys")" = "$key_1" ] \
    || fail "key file changed across restart"
logs_have "$C" "Reading from key file /etc/d2ray/certs/keys ..." \
    || fail "second run did not reuse persisted key"
public_2="$("$DOCKER" logs "$C" 2>&1 \
    | sed -n 's/^PUBLIC_KEY: //p' | tail -n 1)"
[ "$public_2" = "$public_1" ] || fail "public key changed across restart"
[ ! -e "$DATA/users/stale-marker" ] \
    || fail "users directory was not regenerated on restart"
[ -f "$DATA/users/alice/link.txt" ] \
    || fail "users link missing after restart"
grep -Fq "@example.com:8443/" "$DATA/users/alice/link.txt" \
    || fail "link was not regenerated with current PORT"
[ -d "$DATA/logs" ] || fail "logs directory missing after restart"
"$DOCKER" exec "$C" grep -Fq "\"privateKey\": \"$key_1\"" /opt/xray/d2ray.json \
    || fail "second run config did not reuse persisted private key"
pass "persistence across restart"

echo "All persistence tests passed"
