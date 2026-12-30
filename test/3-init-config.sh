#!/bin/sh
# Validate init.py rendering, links/QR codes, key handling, and env validation.
set -eu

. "$(dirname "$0")/common.sh"

require_docker
require_image

"$DOCKER" run --rm --network none \
    -v "$TEST_DIR:/test:ro" \
    -e TEST_TARGET_HOST="$TARGET_HOST" \
    -i --entrypoint sh "$IMAGE" -s <<'INNER'
set -eu
. /test/container.sh

prepare
setup_keypair

echo "== 5.1 default config rendering =="
render "default configs" true true true false
for needle in \
    "Initializing d2ray..." \
    "HOST: example.com" \
    "PORT: 443" \
    "TARGET_PORT: 443" \
    "TARGET_HOST: ${TARGET_HOST}" \
    "BLOCK_CN: True" \
    "BLOCK_ADS: True" \
    "BLOCK_LOCAL: True" \
    "PROXY_PROTOCOL: False" \
    "LOG_LEVEL: warning" \
    "USERS: alice, bob" \
    "Processing config files..." \
    "Generating shareable links..." \
    "Initialization completed."; do
    grep -Fq -- "$needle" "${WORKDIR}/init.log" \
        || { cat "${WORKDIR}/init.log"; fail "missing init log: $needle"; }
done
if grep -Fq -- "$PRIVATE_KEY" "${WORKDIR}/init.log"; then
    fail "init log leaked PRIVATE_KEY"
fi
[ ! -e /opt/xray/d2ray.json.in ] || fail "d2ray.json.in was not removed"
[ ! -e /opt/xray/d2ray-ip.json.in ] || fail "d2ray-ip.json.in was not removed"
python3 /test/check_configs.py \
    true true true false "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice,bob \
    || fail "default rendered config mismatch"
pass "default config rendering"

echo "== 5.2 shareable links and QR codes =="
for user in alice bob; do
    linkf="/etc/d2ray/users/${user}/link.txt"
    qrf="/etc/d2ray/users/${user}/qrcode.png"
    [ -f "$linkf" ] || fail "missing link file for ${user}"
    [ -s "$qrf" ] || fail "missing or empty QR code for ${user}"
    expected="vless://${user}@example.com:443/?type=tcp&flow=xtls-rprx-vision&security=reality&sni=${TARGET_HOST}&fp=chrome&pbk=${PUBLIC_KEY}&tfo=1#example.com"
    actual=$(cat "$linkf")
    [ "$actual" = "$expected" ] || fail "unexpected link for ${user}: ${actual}"
    grep -Fq "User \"${user}\":" "${WORKDIR}/init.log" \
        || fail "init log missing user ${user}"
    grep -Fq "$expected" "${WORKDIR}/init.log" \
        || fail "init log missing link for ${user}"
done
render "special user" true true false false example.com 443 "$TARGET_HOST" 443 warning 'alice@example'
special_expected="vless://alice%40example@example.com:443/?type=tcp&flow=xtls-rprx-vision&security=reality&sni=${TARGET_HOST}&fp=chrome&pbk=${PUBLIC_KEY}&tfo=1#example.com"
[ "$(cat /etc/d2ray/users/alice@example/link.txt)" = "$special_expected" ] \
    || fail "special user link was not URL-encoded"
[ -s /etc/d2ray/users/alice@example/qrcode.png ] \
    || fail "missing QR code for special user"
pass "shareable links and QR codes"

echo "== 5.3 key generation and reuse =="
rm -f "$KEY_FILE"
restore_templates
if ! env -i \
    PATH="${TEST_PATH}" \
    HOST=example.com \
    PORT=443 \
    TARGET_HOST="${TARGET_HOST}" \
    TARGET_PORT=443 \
    USERS=alice \
    BLOCK_CN=true \
    BLOCK_ADS=true \
    BLOCK_LOCAL=true \
    PROXY_PROTOCOL=false \
    LOG_LEVEL=warning \
    python3 /opt/init.py > "${WORKDIR}/keygen1.log" 2>&1
then
    cat "${WORKDIR}/keygen1.log"
    fail "init.py failed while generating keys"
fi
grep -Fq 'Generating new keys...' "${WORKDIR}/keygen1.log" \
    || fail "init.py did not generate keys"
[ -s "$KEY_FILE" ] || fail "generated key file is missing"
generated_key=$(cat "$KEY_FILE")
derived_public=$(/opt/xray/xray x25519 -i "${generated_key}" | sed -n 's/^Password (PublicKey): //p')
grep -Fq "PUBLIC_KEY: ${derived_public}" "${WORKDIR}/keygen1.log" \
    || fail "generated public key mismatch"
restore_templates
if ! env -i \
    PATH="${TEST_PATH}" \
    HOST=example.com \
    PORT=443 \
    TARGET_HOST="${TARGET_HOST}" \
    TARGET_PORT=443 \
    USERS=alice \
    BLOCK_CN=true \
    BLOCK_ADS=true \
    BLOCK_LOCAL=true \
    PROXY_PROTOCOL=false \
    LOG_LEVEL=warning \
    python3 /opt/init.py > "${WORKDIR}/keygen2.log" 2>&1
then
    cat "${WORKDIR}/keygen2.log"
    fail "init.py failed while reusing keys"
fi
grep -Fq 'Reading from key file' "${WORKDIR}/keygen2.log" \
    || fail "init.py did not reuse key file"
[ "$(cat "$KEY_FILE")" = "${generated_key}" ] \
    || fail "key file changed on reuse"
python3 /test/check_configs.py \
    true true true false "${TARGET_HOST}" 443 warning "${generated_key}" alice \
    || fail "reused-key rendered config mismatch"
restore_templates
pass "key generation and reuse"

echo "== 5.4 PROXY_PROTOCOL rendering =="
render "proxy protocol enabled" true true false true
grep -Fq "PROXY_PROTOCOL: True" "${WORKDIR}/init.log" \
    || fail "init log missing PROXY_PROTOCOL: True"
python3 /test/check_configs.py \
    true true false true "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice,bob \
    || fail "PROXY_PROTOCOL=true config mismatch"
render "proxy protocol disabled" true true false false
grep -Fq "PROXY_PROTOCOL: False" "${WORKDIR}/init.log" \
    || fail "init log missing PROXY_PROTOCOL: False"
python3 /test/check_configs.py \
    true true false false "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice,bob \
    || fail "PROXY_PROTOCOL=false config mismatch"
restore_templates
rm -rf /etc/d2ray/users
if ! env -i \
    PATH="${TEST_PATH}" \
    HOST=example.com \
    PORT=443 \
    TARGET_HOST="${TARGET_HOST}" \
    TARGET_PORT=443 \
    USERS=alice \
    BLOCK_CN=true \
    BLOCK_ADS=true \
    BLOCK_LOCAL=true \
    PROXY_PROTOCOL=" TRUE " \
    PRIVATE_KEY="${PRIVATE_KEY}" \
    LOG_LEVEL=warning \
    python3 /opt/init.py > "${WORKDIR}/proxy_true.log" 2>&1
then
    cat "${WORKDIR}/proxy_true.log"
    fail "PROXY_PROTOCOL whitespace/case was rejected"
fi
grep -Fq "PROXY_PROTOCOL: True" "${WORKDIR}/proxy_true.log" \
    || fail "PROXY_PROTOCOL TRUE did not normalize to true"
grep -Fq '"acceptProxyProtocol": true' /opt/xray/d2ray.json \
    || fail "PROXY_PROTOCOL TRUE did not render acceptProxyProtocol"
restore_templates
pass "PROXY_PROTOCOL rendering"

echo "== 5.5 block flag rendering =="
render "blocking disabled" false false false false
python3 /test/check_configs.py \
    false false false false "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice,bob \
    || fail "blocking-disabled config mismatch"
render "mixed blocking" true false true false
python3 /test/check_configs.py \
    true false true false "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice,bob \
    || fail "mixed-blocking config mismatch"
pass "block flag rendering"

echo "== 5.6 port, target, and log variables =="
render "variable overrides" true true false false localhost 8443 example.org 8443 debug alice "${PRIVATE_KEY}"
python3 /test/check_configs.py \
    true true false false example.org 8443 debug "${PRIVATE_KEY}" alice \
    || fail "variable override config mismatch"
expected="vless://alice@localhost:8443/?type=tcp&flow=xtls-rprx-vision&security=reality&sni=example.org&fp=chrome&pbk=${PUBLIC_KEY}&tfo=1#localhost"
[ "$(cat /etc/d2ray/users/alice/link.txt)" = "$expected" ] \
    || fail "variable override link mismatch"
restore_templates
rm -rf /etc/d2ray/users
if ! env -i \
    PATH="${TEST_PATH}" \
    HOST=example.com \
    TARGET_HOST="${TARGET_HOST}" \
    USERS=alice \
    PRIVATE_KEY="${PRIVATE_KEY}" \
    python3 /opt/init.py > "${WORKDIR}/defaults.log" 2>&1
then
    cat "${WORKDIR}/defaults.log"
    fail "init.py failed with default optional variables"
fi
grep -Fq "PORT: 443" "${WORKDIR}/defaults.log" || fail "PORT did not default to 443"
grep -Fq "TARGET_PORT: 443" "${WORKDIR}/defaults.log" || fail "TARGET_PORT did not default to 443"
grep -Fq "LOG_LEVEL: warning" "${WORKDIR}/defaults.log" || fail "LOG_LEVEL did not default to warning"
python3 /test/check_configs.py \
    true true true false "${TARGET_HOST}" 443 warning "${PRIVATE_KEY}" alice \
    || fail "default optional-variable config mismatch"
restore_templates
pass "port, target, and log variables"

echo "== 5.7 environment validation failures =="
expect_init_fail 'Missing required environment variable "HOST".' \
    TARGET_HOST="${TARGET_HOST}" \
    USERS=alice \
    PRIVATE_KEY="${PRIVATE_KEY}"
expect_init_fail 'Missing required environment variable "TARGET_HOST".' \
    HOST=example.com \
    USERS=alice \
    PRIVATE_KEY="${PRIVATE_KEY}"
expect_init_fail 'Missing required environment variable "USERS".' \
    HOST=example.com \
    TARGET_HOST="${TARGET_HOST}" \
    PRIVATE_KEY="${PRIVATE_KEY}"
expect_init_fail 'ValueError' \
    HOST=example.com \
    TARGET_HOST="${TARGET_HOST}" \
    USERS=alice \
    PRIVATE_KEY="${PRIVATE_KEY}" \
    PORT=abc
expect_init_fail 'ValueError' \
    HOST=example.com \
    TARGET_HOST="${TARGET_HOST}" \
    USERS=alice \
    PRIVATE_KEY="${PRIVATE_KEY}" \
    TARGET_PORT=abc
for bad in maybe 1 yes on; do
    expect_init_fail "Invalid PROXY_PROTOCOL value \"${bad}\". Use \"true\" or \"false\"." \
        HOST=example.com \
        TARGET_HOST="${TARGET_HOST}" \
        USERS=alice \
        PRIVATE_KEY="${PRIVATE_KEY}" \
        PROXY_PROTOCOL="${bad}"
done
for var in BLOCK_CN BLOCK_ADS BLOCK_LOCAL; do
    expect_init_fail "Invalid ${var} value \"maybe\". Use \"true\" or \"false\"." \
        HOST=example.com \
        TARGET_HOST="${TARGET_HOST}" \
        USERS=alice \
        PRIVATE_KEY="${PRIVATE_KEY}" \
        "${var}=maybe"
done
[ ! -e /opt/xray/d2ray.json ] || fail "invalid environment left d2ray.json behind"
[ ! -e /opt/xray/d2ray-ip.json ] || fail "invalid environment left d2ray-ip.json behind"
pass "environment validation failures"

echo "All init.py configuration tests passed"
INNER

pass "init.py configuration tests"
