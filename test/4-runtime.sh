#!/bin/sh
# Runtime Xray/REALITY, routing, blocking, and PROXY protocol tests.
set -eu

. "$(dirname "$0")/common.sh"

require_docker
require_image

net_args=""
if [ -n "${TEST_NETWORK:-}" ]; then
    net_args="--network ${TEST_NETWORK}"
fi

# shellcheck disable=SC2086
"$DOCKER" run --rm $net_args \
    -v "$TEST_DIR:/test:ro" \
    -e TEST_TARGET_HOST="$TARGET_HOST" \
    -i --entrypoint sh "$IMAGE" -s <<'INNER'
set -eu
. /test/container.sh

prepare
setup_keypair
start_http_fixture

echo "== 6.1 runtime harness startup and cleanup =="
render "harness default" true true false false
start_services
expect_proxy_ok "harness startup"
stop_services
for port in 1080 8443 1081; do
    wait_port_closed "$port" || fail "port ${port} remained open after stop_services"
done
pass "runtime harness startup and cleanup"

echo "== 6.2 blocking enabled, local allowed =="
render "blocking enabled, local allowed" true true false false
start_services
expect_proxy_ok "allowed proxied traffic"
expect_proxy_fail "block_cn" www.baidu.com 80
wait_log_fixed /etc/d2ray/logs/access.log 'www.baidu.com:80 [block]'
expect_proxy_fail "block_ads" doubleclick.net 80
wait_log_fixed /etc/d2ray/logs/access.log 'doubleclick.net:80 [block]'
pass "blocking enabled, local allowed"

echo "== 6.3 REALITY certificate handshake =="
check_cert_spoof
pass "REALITY certificate handshake"
stop_services

echo "== 6.4 local blocking enabled =="
render "blocking disabled, block_local" false false true false
start_services
expect_proxy_fail "block_local" 127.0.0.1 18080
wait_log_fixed /etc/d2ray/logs/access_ip.log '127.0.0.1:18080'
if ! grep -Fq 'block' /etc/d2ray/logs/access_ip.log; then
    cat /etc/d2ray/logs/access_ip.log >&2 2>/dev/null || true
    fail "block_local request was not routed to the block outbound"
fi
pass "local blocking enabled"
stop_services

echo "== 6.5 PROXY protocol real client IP =="
render "proxy protocol enabled" true true false true
python3 /test/proxy_header_forwarder.py 1082 8443 \
    > "${WORKDIR}/forwarder.log" 2>&1 &
FWD_PID=$!
PIDS="${PIDS} ${FWD_PID}"
wait_port 1082 || fail "PROXY header forwarder did not start"
start_services 1082
expect_proxy_ok "proxy protocol traffic"
wait_log_fixed /etc/d2ray/logs/access.log '203.0.113.7'
pass "PROXY protocol real client IP"
stop_services

echo "== 6.6 service lifecycle and cleanup =="
for port in 1080 8443 1081 1082; do
    wait_port_closed "$port" || fail "port ${port} remained open after stop_services"
done
pass "service lifecycle and cleanup"

echo "== 6.7 deprecated-configuration regression =="
render "deprecated regression" true true true false
python3 /test/check_configs.py \
    true true true false "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice,bob \
    || fail "rendered configs did not match expected shape"
if grep -RFq '"protocol": "blackhole"' /opt/xray/d2ray.json /opt/xray/d2ray-ip.json; then
    fail "deprecated blackhole outbound remains"
fi
pass "deprecated-configuration regression"

echo "All runtime functional tests passed"
INNER

pass "runtime functional tests"
