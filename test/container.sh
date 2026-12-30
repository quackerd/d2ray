#!/bin/sh
# In-container helpers for the d2ray test scripts. Mount test/ at /test.

TEST_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
TARGET_HOST="${TEST_TARGET_HOST:-www.cloudflare.com}"
KEY_FILE=/etc/d2ray/certs/keys

WORKDIR=""
PIDS=""
CLIENT_PID=""
MAIN_PID=""
IP_PID=""
FWD_PID=""
HTTP_PID=""
KEY_EXISTED=0
PRIVATE_KEY=""
PUBLIC_KEY=""

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

pass() {
    echo "ok - $*"
}

cleanup() {
    for pid in $PIDS $CLIENT_PID $MAIN_PID $IP_PID $FWD_PID $HTTP_PID; do
        [ -n "$pid" ] || continue
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    if [ -n "$WORKDIR" ] && [ -d "$WORKDIR" ]; then
        if [ -f "${WORKDIR}/d2ray.json.in" ]; then
            cp -f "${WORKDIR}/d2ray.json.in" /opt/xray/d2ray.json.in
        fi
        if [ -f "${WORKDIR}/d2ray-ip.json.in" ]; then
            cp -f "${WORKDIR}/d2ray-ip.json.in" /opt/xray/d2ray-ip.json.in
        fi
        if [ "${KEY_EXISTED}" = "1" ] && [ -f "${WORKDIR}/keys.backup" ]; then
            cp -f "${WORKDIR}/keys.backup" "$KEY_FILE"
        else
            rm -f "$KEY_FILE"
        fi
    fi
    if [ -n "$WORKDIR" ]; then
        rm -rf "$WORKDIR"
    fi
}

prepare() {
    WORKDIR=$(mktemp -d)
    mkdir -p /etc/d2ray/logs /etc/d2ray/certs
    cp /opt/xray/d2ray.json.in "${WORKDIR}/d2ray.json.in"
    cp /opt/xray/d2ray-ip.json.in "${WORKDIR}/d2ray-ip.json.in"
    if [ -f "$KEY_FILE" ]; then
        cp -f "$KEY_FILE" "${WORKDIR}/keys.backup"
        KEY_EXISTED=1
    fi
    trap cleanup EXIT
}

restore_templates() {
    cp -f "${WORKDIR}/d2ray.json.in" /opt/xray/d2ray.json.in
    cp -f "${WORKDIR}/d2ray-ip.json.in" /opt/xray/d2ray-ip.json.in
}

setup_keypair() {
    if ! /opt/xray/xray x25519 > "${WORKDIR}/keys" 2>&1; then
        cat "${WORKDIR}/keys"
        fail "xray x25519 failed"
    fi
    PRIVATE_KEY=$(sed -n 's/^PrivateKey: //p' "${WORKDIR}/keys")
    if ! /opt/xray/xray x25519 -i "${PRIVATE_KEY}" > "${WORKDIR}/pubkeys" 2>&1; then
        cat "${WORKDIR}/pubkeys"
        fail "xray x25519 -i failed"
    fi
    PUBLIC_KEY=$(sed -n 's/^Password (PublicKey): //p' "${WORKDIR}/pubkeys")
    if [ -z "${PRIVATE_KEY}" ] || [ -z "${PUBLIC_KEY}" ]; then
        fail "could not derive REALITY key pair"
    fi
}

wait_port() {
    port=$1
    i=0
    while [ "$i" -lt 100 ]; do
        if python3 - "$port" <<'PY'
import socket
import sys

sock = socket.socket()
sock.settimeout(0.2)
try:
    sock.connect(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(1)
finally:
    sock.close()
PY
        then
            return 0
        fi
        i=$((i + 1))
        sleep 0.1
    done
    echo "FAIL: port ${port} did not become ready" >&2
    return 1
}

wait_port_closed() {
    port=$1
    i=0
    while [ "$i" -lt 50 ]; do
        if python3 - "$port" <<'PY'
import socket
import sys

sock = socket.socket()
sock.settimeout(0.2)
try:
    sock.connect(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(0)
finally:
    sock.close()
sys.exit(1)
PY
        then
            return 0
        fi
        i=$((i + 1))
        sleep 0.1
    done
    echo "FAIL: port ${port} is still listening" >&2
    return 1
}

wait_log_fixed() {
    file=$1
    needle=$2
    i=0
    while [ "$i" -lt 300 ]; do
        if grep -Fq "$needle" "$file" 2>/dev/null; then
            return 0
        fi
        i=$((i + 1))
        sleep 0.1
    done
    echo "FAIL: expected '$needle' in $file" >&2
    cat "$file" >&2 2>/dev/null || true
    return 1
}

render() {
    case_name=$1
    block_cn=$2
    block_ads=$3
    block_local=$4
    proxy_protocol=${5:-false}
    host=${6:-example.com}
    port=${7:-443}
    target_host=${8:-$TARGET_HOST}
    target_port=${9:-443}
    log_level=${10:-warning}
    users=${11:-alice,bob}

    if [ -z "${PRIVATE_KEY:-}" ]; then
        setup_keypair
    fi
    private_key=${12:-$PRIVATE_KEY}

    restore_templates
    rm -rf /etc/d2ray/users

    if ! env -i \
        PATH="${TEST_PATH}" \
        HOST="${host}" \
        PORT="${port}" \
        TARGET_HOST="${target_host}" \
        TARGET_PORT="${target_port}" \
        USERS="${users}" \
        BLOCK_CN="${block_cn}" \
        BLOCK_ADS="${block_ads}" \
        BLOCK_LOCAL="${block_local}" \
        PROXY_PROTOCOL="${proxy_protocol}" \
        PRIVATE_KEY="${private_key}" \
        LOG_LEVEL="${log_level}" \
        python3 /opt/init.py > "${WORKDIR}/init.log" 2>&1
    then
        cat "${WORKDIR}/init.log"
        fail "init.py failed (${case_name})"
    fi

    if ! grep -Fq "sni=${target_host}" "${WORKDIR}/init.log"; then
        cat "${WORKDIR}/init.log"
        fail "shareable link did not use TARGET_HOST as SNI (${case_name})"
    fi

    if [ "${proxy_protocol}" = "true" ]; then
        if ! grep -Fq '"acceptProxyProtocol": true' /opt/xray/d2ray.json; then
            cat /opt/xray/d2ray.json
            fail "PROXY_PROTOCOL=true did not enable acceptProxyProtocol (${case_name})"
        fi
    elif grep -Fq 'acceptProxyProtocol' /opt/xray/d2ray.json; then
        cat /opt/xray/d2ray.json
        fail "acceptProxyProtocol present without PROXY_PROTOCOL (${case_name})"
    fi

    for cfg in /opt/xray/d2ray.json /opt/xray/d2ray-ip.json; do
        if ! out=$(/opt/xray/xray run -test -c "$cfg" 2>&1); then
            printf '%s\n' "$out"
            fail "xray rejected ${cfg} (${case_name})"
        fi
        # Known warning for the current config: fixed internal port 8443.
        if printf '%s\n' "$out" \
            | grep -Eiv 'REALITY: Listening on non-443 ports' \
            | grep -Eiq '\[warning\]|deprecated'
        then
            printf '%s\n' "$out"
            fail "xray config emitted warnings (${case_name})"
        fi
    done
}

start_http_fixture() {
    python3 /test/http_fixture.py 18080 > "${WORKDIR}/http.log" 2>&1 &
    HTTP_PID=$!
    PIDS="${PIDS} ${HTTP_PID}"
    wait_port 18080 || fail "HTTP fixture did not start"
}

start_services() {
    client_target_port=${1:-8443}
    rm -f /etc/d2ray/logs/access.log /etc/d2ray/logs/error.log \
          /etc/d2ray/logs/access_ip.log /etc/d2ray/logs/error_ip.log

    /opt/xray/xray run -c /opt/xray/d2ray-ip.json > "${WORKDIR}/ip.log" 2>&1 &
    IP_PID=$!
    PIDS="${PIDS} ${IP_PID}"

    /opt/xray/xray run -c /opt/xray/d2ray.json > "${WORKDIR}/main.log" 2>&1 &
    MAIN_PID=$!
    PIDS="${PIDS} ${MAIN_PID}"

    wait_port 1080 || fail "ip-audit listener did not start"
    wait_port 8443 || fail "main listener did not start"

    cat > "${WORKDIR}/client.json" <<EOF
{
  "log": {"loglevel": "warning"},
  "inbounds": [
    {
      "listen": "127.0.0.1",
      "port": 1081,
      "protocol": "socks",
      "settings": {"auth": "noauth", "udp": true}
    }
  ],
  "outbounds": [
    {
      "protocol": "vless",
      "settings": {
        "address": "127.0.0.1",
        "port": ${client_target_port},
        "id": "alice",
        "encryption": "none",
        "flow": "xtls-rprx-vision"
      },
      "streamSettings": {
        "network": "raw",
        "security": "reality",
        "realitySettings": {
          "serverName": "${TARGET_HOST}",
          "fingerprint": "chrome",
          "password": "${PUBLIC_KEY}",
          "shortId": "",
          "spiderX": "/"
        }
      }
    }
  ]
}
EOF
    /opt/xray/xray run -c "${WORKDIR}/client.json" > "${WORKDIR}/client.log" 2>&1 &
    CLIENT_PID=$!
    PIDS="${PIDS} ${CLIENT_PID}"
    wait_port 1081 || fail "test client listener did not start"
}

stop_services() {
    for pid in "${CLIENT_PID}" "${MAIN_PID}" "${IP_PID}" "${FWD_PID}"; do
        if [ -n "${pid}" ]; then
            kill "${pid}" 2>/dev/null || true
        fi
    done
    if [ -n "${CLIENT_PID}" ]; then wait "${CLIENT_PID}" 2>/dev/null || true; fi
    if [ -n "${MAIN_PID}" ]; then wait "${MAIN_PID}" 2>/dev/null || true; fi
    if [ -n "${IP_PID}" ]; then wait "${IP_PID}" 2>/dev/null || true; fi
    if [ -n "${FWD_PID}" ]; then wait "${FWD_PID}" 2>/dev/null || true; fi
    CLIENT_PID=""
    MAIN_PID=""
    IP_PID=""
    FWD_PID=""
}

expect_proxy_ok() {
    name=$1
    if ! out=$(python3 /test/proxy_get.py 127.0.0.1 1081 127.0.0.1 18080 30 2>"${WORKDIR}/proxy.err"); then
        cat "${WORKDIR}/proxy.err"
        fail "allowed proxied request failed (${name})"
    fi
    if ! printf '%s' "$out" | grep -q 'ALLOWED_OK'; then
        printf '%s\n' "$out"
        fail "unexpected proxied response (${name})"
    fi
}

expect_proxy_fail() {
    name=$1
    host=$2
    port=$3
    if out=$(python3 /test/proxy_get.py 127.0.0.1 1081 "$host" "$port" 30 2>"${WORKDIR}/proxy.err"); then
        if printf '%s' "$out" | grep -q 'HTTP/1.1 200'; then
            printf '%s\n' "$out"
            fail "blocked request unexpectedly succeeded (${name})"
        fi
    fi
}

check_cert_spoof() {
    python3 /test/check_cert_spoof.py "${TARGET_HOST}" \
        || fail "REALITY certificate spoofing check failed"
}

expect_init_fail() {
    expected=$1
    shift
    restore_templates
    rm -rf /etc/d2ray/users
    rm -f /opt/xray/d2ray.json /opt/xray/d2ray-ip.json
    if env -i PATH="${TEST_PATH}" "$@" python3 /opt/init.py > "${WORKDIR}/invalid.log" 2>&1; then
        cat "${WORKDIR}/invalid.log"
        fail "invalid environment was accepted: $*"
    fi
    if ! grep -Fq "$expected" "${WORKDIR}/invalid.log"; then
        cat "${WORKDIR}/invalid.log"
        fail "expected '${expected}' for: $*"
    fi
}
