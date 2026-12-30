#!/bin/sh
# Verify s6 startup ordering, crash recovery, and graceful shutdown.
set -eu

. "$(dirname "$0")/common.sh"

require_docker
require_image

C="d2ray-supervision-$$"
TEST_PRIVATE_KEY="KE5MCI5e395fub55O1lsNPzvWw9nNAyCaecRSp3BvHg"

cleanup() {
    remove_container "$C"
}
trap cleanup EXIT INT TERM

wait_new_pid() {
    description="$1"
    timeout_seconds="$2"
    old_pid="$3"
    pattern="$4"
    printf '  %s ...' "$description"
    n=0
    while [ "$n" -lt $((timeout_seconds * 2)) ]; do
        new_pid="$(container_pid "$C" xray "$pattern" 2>/dev/null || true)"
        if [ -n "$new_pid" ] && [ "$new_pid" != "$old_pid" ]; then
            printf ' OK\n'
            return 0
        fi
        printf '.'
        sleep 0.5
        n=$((n + 1))
    done
    printf ' TIMEOUT\n'
    return 1
}

echo "== 8.1 s6 startup ordering =="
"$DOCKER" run -d --name "$C" --network none \
    -e HOST=example.com \
    -e PORT=443 \
    -e TARGET_HOST=localhost \
    -e TARGET_PORT=443 \
    -e USERS=alice \
    -e PRIVATE_KEY="$TEST_PRIVATE_KEY" \
    -e LOG_LEVEL=warning \
    "$IMAGE" >/dev/null

wait_until "init completed" 30 logs_have "$C" "Initialization completed."
wait_until "xray-ip listener ready" 30 container_port_open "$C" 1080
wait_until "xray listener ready" 30 container_port_open "$C" 8443

ip_pid="$(container_pid "$C" xray "d2ray-ip.json")"
main_pid="$(container_pid "$C" xray "d2ray.json")"
[ -n "$ip_pid" ] || fail "xray-ip pid not found"
[ -n "$main_pid" ] || fail "xray pid not found"
[ "$ip_pid" != "$main_pid" ] || fail "xray and xray-ip share a pid"
[ "$(container_process_uid "$C" "$ip_pid")" = "1000" ] \
    || fail "xray-ip is not running as docker uid 1000"
[ "$(container_process_uid "$C" "$main_pid")" = "1000" ] \
    || fail "xray is not running as docker uid 1000"
pass "s6 startup ordering"

echo "== 8.2 crash recovery =="
"$DOCKER" exec "$C" kill -9 "$main_pid"
wait_new_pid "xray restarted by s6" 30 "$main_pid" "d2ray.json" \
    || fail "xray was not restarted"
wait_until "xray listener recovered" 30 container_port_open "$C" 8443
main_pid_2="$(container_pid "$C" xray "d2ray.json")"
[ "$(container_pid "$C" xray "d2ray-ip.json")" = "$ip_pid" ] \
    || fail "xray-ip restarted when xray was killed"
pass "xray crash recovery"

"$DOCKER" exec "$C" kill -9 "$ip_pid"
wait_new_pid "xray-ip restarted by s6" 30 "$ip_pid" "d2ray-ip.json" \
    || fail "xray-ip was not restarted"
wait_until "xray-ip listener recovered" 30 container_port_open "$C" 1080
ip_pid_2="$(container_pid "$C" xray "d2ray-ip.json")"
[ "$(container_pid "$C" xray "d2ray.json")" = "$main_pid_2" ] \
    || fail "xray restarted when xray-ip was killed"
pass "xray-ip crash recovery"

sleep 2
[ "$(container_pid "$C" xray "d2ray.json")" = "$main_pid_2" ] \
    || fail "xray is restart looping"
[ "$(container_pid "$C" xray "d2ray-ip.json")" = "$ip_pid_2" ] \
    || fail "xray-ip is restart looping"
pass "no restart loop"

echo "== 8.3 graceful shutdown =="
"$DOCKER" stop -t 10 "$C" >/dev/null
wait_until "container exited" 20 container_exited "$C"
logs_lack "$C" "Traceback" || fail "traceback during shutdown"
pass "graceful shutdown"

echo "All s6 supervision tests passed"
