#!/bin/sh
# Validate rendered Xray configs and exercise d2ray behavior inside the image.
# Intended to run inside the built image, e.g.:
#   docker run --rm -i --entrypoint sh d2ray:latest -s < test/test.sh
#
# Xray warnings/deprecations are treated as failures, except the known current
# REALITY non-443 warning and blackhole deprecation warning.

set -eu

WORKDIR=$(mktemp -d)
PIDS=""
CLIENT_PID=""
MAIN_PID=""
IP_PID=""
TARGET_HOST="${TEST_TARGET_HOST:-www.cloudflare.com}"

cleanup() {
    for pid in $PIDS; do
        kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    if [ -f "${WORKDIR}/d2ray.json.in" ]; then
        cp -f "${WORKDIR}/d2ray.json.in" /opt/xray/d2ray.json.in
    fi
    if [ -f "${WORKDIR}/d2ray-ip.json.in" ]; then
        cp -f "${WORKDIR}/d2ray-ip.json.in" /opt/xray/d2ray-ip.json.in
    fi
    rm -rf "${WORKDIR}"
}
trap cleanup EXIT

cp /opt/xray/d2ray.json.in "${WORKDIR}/d2ray.json.in"
cp /opt/xray/d2ray-ip.json.in "${WORKDIR}/d2ray-ip.json.in"

mkdir -p /etc/d2ray/logs /etc/d2ray/certs

/opt/xray/xray x25519 > "${WORKDIR}/keys"
PRIVATE_KEY=$(sed -n 's/^PrivateKey: //p' "${WORKDIR}/keys")
/opt/xray/xray x25519 -i "${PRIVATE_KEY}" > "${WORKDIR}/pubkeys"
PUBLIC_KEY=$(sed -n 's/^Password (PublicKey): //p' "${WORKDIR}/pubkeys")
if [ -z "${PRIVATE_KEY}" ] || [ -z "${PUBLIC_KEY}" ]; then
    echo "FAIL: could not derive REALITY key pair" >&2
    exit 1
fi

wait_port() {
    port=$1
    i=0
    while [ "$i" -lt 100 ]; do
        if python3 - "$port" <<'PY'
import socket, sys
s = socket.socket()
s.settimeout(0.2)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(1)
finally:
    s.close()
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

# Minimal SOCKS5 CONNECT + HTTP GET client (curl/openssl are not in the image).
cat > "${WORKDIR}/proxy_get.py" <<'PY'
import socket, struct, sys

proxy_host, proxy_port, dest_host, dest_port, timeout = (
    sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4]), float(sys.argv[5])
)

def recv_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError("unexpected EOF")
        data += chunk
    return data

sock = socket.create_connection((proxy_host, proxy_port), timeout)
sock.settimeout(timeout)
try:
    sock.sendall(b"\x05\x01\x00")
    if recv_exact(sock, 2) != b"\x05\x00":
        raise RuntimeError("SOCKS5 auth negotiation failed")
    try:
        addr = socket.inet_aton(dest_host)
        atyp = b"\x01"
    except OSError:
        try:
            addr = socket.inet_pton(socket.AF_INET6, dest_host)
            atyp = b"\x04"
        except OSError:
            encoded = dest_host.encode()
            addr = bytes([len(encoded)]) + encoded
            atyp = b"\x03"
    sock.sendall(b"\x05\x01\x00" + atyp + addr + struct.pack("!H", dest_port))
    head = recv_exact(sock, 4)
    if head[1] != 0:
        raise RuntimeError("SOCKS5 connect failed: %d" % head[1])
    if head[3] == 1:
        recv_exact(sock, 4)
    elif head[3] == 3:
        n = recv_exact(sock, 1)[0]
        recv_exact(sock, n)
    elif head[3] == 4:
        recv_exact(sock, 16)
    recv_exact(sock, 2)
    sock.sendall(
        ("GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n" % dest_host).encode()
    )
    data = b""
    while True:
        chunk = sock.recv(4096)
        if not chunk:
            break
        data += chunk
    sys.stdout.buffer.write(data)
finally:
    sock.close()
PY

# Local HTTP server for allowed/blocked proxied traffic tests.
python3 - 18080 <<'PY' > "${WORKDIR}/http.log" 2>&1 &
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ALLOWED_OK")
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
PIDS="${PIDS} $!"
wait_port 18080

render() {
    case_name=$1
    block_cn=$2
    block_ads=$3
    block_local=$4

    echo "==> ${case_name}"

    cp -f "${WORKDIR}/d2ray.json.in" /opt/xray/d2ray.json.in
    cp -f "${WORKDIR}/d2ray-ip.json.in" /opt/xray/d2ray-ip.json.in

    if ! env -i \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        HOST=example.com \
        PORT=443 \
        TARGET_HOST="${TARGET_HOST}" \
        TARGET_PORT=443 \
        USERS=alice,bob \
        BLOCK_CN="${block_cn}" \
        BLOCK_ADS="${block_ads}" \
        BLOCK_LOCAL="${block_local}" \
        PRIVATE_KEY="${PRIVATE_KEY}" \
        LOG_LEVEL=warning \
        python3 /opt/init.py > "${WORKDIR}/init.log" 2>&1
    then
        cat "${WORKDIR}/init.log"
        echo "FAIL: init.py failed (${case_name})" >&2
        exit 1
    fi

    if ! grep -q "sni=${TARGET_HOST}" "${WORKDIR}/init.log"; then
        cat "${WORKDIR}/init.log"
        echo "FAIL: shareable link did not use TARGET_HOST as SNI (${case_name})" >&2
        exit 1
    fi

    for cfg in /opt/xray/d2ray.json /opt/xray/d2ray-ip.json; do
        if ! out=$(/opt/xray/xray run -test -c "$cfg" 2>&1); then
            printf '%s\n' "$out"
            echo "FAIL: xray rejected ${cfg} (${case_name})" >&2
            exit 1
        fi
        # Known warnings for the current config: fixed internal port 8443 and
        # the existing blackhole outbound deprecation.
        if printf '%s\n' "$out" \
            | grep -Eiv 'REALITY: Listening on non-443 ports|This feature "blackhole" outbound is deprecated' \
            | grep -Eiq '\[warning\]|deprecated'
        then
            printf '%s\n' "$out"
            echo "FAIL: xray config emitted warnings (${case_name})" >&2
            exit 1
        fi
    done
}

start_services() {
    rm -f /etc/d2ray/logs/access.log /etc/d2ray/logs/error.log \
          /etc/d2ray/logs/access_ip.log /etc/d2ray/logs/error_ip.log

    /opt/xray/xray run -c /opt/xray/d2ray-ip.json > "${WORKDIR}/ip.log" 2>&1 &
    IP_PID=$!
    PIDS="${PIDS} ${IP_PID}"

    /opt/xray/xray run -c /opt/xray/d2ray.json > "${WORKDIR}/main.log" 2>&1 &
    MAIN_PID=$!
    PIDS="${PIDS} ${MAIN_PID}"

    wait_port 1080
    wait_port 8443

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
        "port": 8443,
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
    wait_port 1081
}

stop_services() {
    for pid in "${CLIENT_PID}" "${MAIN_PID}" "${IP_PID}"; do
        if [ -n "${pid}" ]; then
            kill "${pid}" 2>/dev/null || true
        fi
    done
    if [ -n "${CLIENT_PID}" ]; then wait "${CLIENT_PID}" 2>/dev/null || true; fi
    if [ -n "${MAIN_PID}" ]; then wait "${MAIN_PID}" 2>/dev/null || true; fi
    if [ -n "${IP_PID}" ]; then wait "${IP_PID}" 2>/dev/null || true; fi
    CLIENT_PID=""
    MAIN_PID=""
    IP_PID=""
}

expect_proxy_ok() {
    name=$1
    if ! out=$(python3 "${WORKDIR}/proxy_get.py" 127.0.0.1 1081 127.0.0.1 18080 30 2>"${WORKDIR}/proxy.err"); then
        cat "${WORKDIR}/proxy.err"
        echo "FAIL: allowed proxied request failed (${name})" >&2
        exit 1
    fi
    if ! printf '%s' "$out" | grep -q 'ALLOWED_OK'; then
        printf '%s\n' "$out"
        echo "FAIL: unexpected proxied response (${name})" >&2
        exit 1
    fi
}

expect_proxy_fail() {
    name=$1
    host=$2
    port=$3
    if out=$(python3 "${WORKDIR}/proxy_get.py" 127.0.0.1 1081 "$host" "$port" 30 2>"${WORKDIR}/proxy.err"); then
        if printf '%s' "$out" | grep -q 'HTTP/1.1 200'; then
            printf '%s\n' "$out"
            echo "FAIL: blocked request unexpectedly succeeded (${name})" >&2
            exit 1
        fi
    fi
}

check_cert_spoof() {
    python3 - "${TARGET_HOST}" <<'PY'
import hashlib, socket, ssl, sys

host = sys.argv[1]
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE

def fetch(address):
    sock = socket.create_connection(address, timeout=30)
    try:
        tls = ctx.wrap_socket(sock, server_hostname=host)
        try:
            return tls.getpeercert(binary_form=True)
        finally:
            tls.close()
    finally:
        sock.close()

target_der = fetch((host, 443))
presented_der = fetch(("127.0.0.1", 8443))
if presented_der != target_der:
    raise SystemExit(
        "FAIL: REALITY did not present the target certificate "
        f"(got {hashlib.sha256(presented_der).hexdigest()}, "
        f"expected {hashlib.sha256(target_der).hexdigest()})"
    )
PY
}

# Case 1: blocking rules active, local destinations allowed.
render "blocking enabled, local allowed" true true false
start_services
expect_proxy_ok "allowed proxied traffic"
expect_proxy_fail "block_cn" www.baidu.com 80
wait_log_fixed /etc/d2ray/logs/access.log 'www.baidu.com:80 [block]'
expect_proxy_fail "block_ads" doubleclick.net 80
wait_log_fixed /etc/d2ray/logs/access.log 'doubleclick.net:80 [block]'
check_cert_spoof
echo "OK: allowed proxied traffic, block_cn, block_ads, cert handshake spoofing"
stop_services

# Case 2: local blocking active, CN/ADS rules disabled.
render "blocking disabled, block_local" false false true
start_services
expect_proxy_fail "block_local" 127.0.0.1 18080
wait_log_fixed /etc/d2ray/logs/access_ip.log '127.0.0.1:18080'
if ! grep -Fq 'block' /etc/d2ray/logs/access_ip.log; then
    cat /etc/d2ray/logs/access_ip.log >&2 2>/dev/null || true
    echo "FAIL: block_local request was not routed to the block outbound" >&2
    exit 1
fi
echo "OK: block_local"
stop_services

echo "All config validation and functional tests passed."
