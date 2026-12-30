#!/bin/sh
# Verify invalid startup environments terminate the container cleanly.
set -eu

. "$(dirname "$0")/common.sh"

require_docker
require_image
require_cmd timeout

TMP="$(mktemp -d)"
cleanup() {
    rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

TEST_PRIVATE_KEY="KE5MCI5e395fub55O1lsNPzvWw9nNAyCaecRSp3BvHg"

expect_startup_failure() {
    description="$1"
    expected="$2"
    shift 2
    log="$TMP/$description.log"
    set +e
    timeout 30 "$DOCKER" run --rm --network none "$@" "$IMAGE" \
        >"$log" 2>&1
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        cat "$log"
        fail "$description: container exited 0, expected non-zero"
    fi
    if [ "$rc" -eq 124 ]; then
        cat "$log"
        fail "$description: container did not exit within timeout"
    fi
    if [ -n "$expected" ]; then
        grep -Fq -- "$expected" "$log" \
            || { cat "$log"; fail "$description: missing error: $expected"; }
    fi
    echo "  $description exited with code $rc"
}

echo "== 7.1 invalid PROXY_PROTOCOL rejected =="
for bad in maybe 1 yes on; do
    expect_startup_failure "invalid-proxy-${bad}" \
        "Invalid PROXY_PROTOCOL value \"${bad}\". Use \"true\" or \"false\"." \
        -e HOST=example.com \
        -e TARGET_HOST="$TARGET_HOST" \
        -e USERS=alice \
        -e PRIVATE_KEY="$TEST_PRIVATE_KEY" \
        -e PROXY_PROTOCOL="$bad"
done
pass "invalid PROXY_PROTOCOL rejected"

echo "== 7.2 other invalid environments rejected =="
expect_startup_failure missing-host \
    'Missing required environment variable "HOST".' \
    -e TARGET_HOST="$TARGET_HOST" \
    -e USERS=alice \
    -e PRIVATE_KEY="$TEST_PRIVATE_KEY"
expect_startup_failure missing-target-host \
    'Missing required environment variable "TARGET_HOST".' \
    -e HOST=example.com \
    -e USERS=alice \
    -e PRIVATE_KEY="$TEST_PRIVATE_KEY"
expect_startup_failure missing-users \
    'Missing required environment variable "USERS".' \
    -e HOST=example.com \
    -e TARGET_HOST="$TARGET_HOST" \
    -e PRIVATE_KEY="$TEST_PRIVATE_KEY"
expect_startup_failure invalid-port \
    'ValueError' \
    -e HOST=example.com \
    -e TARGET_HOST="$TARGET_HOST" \
    -e USERS=alice \
    -e PRIVATE_KEY="$TEST_PRIVATE_KEY" \
    -e PORT=abc
expect_startup_failure invalid-target-port \
    'ValueError' \
    -e HOST=example.com \
    -e TARGET_HOST="$TARGET_HOST" \
    -e USERS=alice \
    -e PRIVATE_KEY="$TEST_PRIVATE_KEY" \
    -e TARGET_PORT=abc
for var in BLOCK_CN BLOCK_ADS BLOCK_LOCAL; do
    expect_startup_failure "invalid-${var}" \
        "Invalid ${var} value \"maybe\". Use \"true\" or \"false\"." \
        -e HOST=example.com \
        -e TARGET_HOST="$TARGET_HOST" \
        -e USERS=alice \
        -e PRIVATE_KEY="$TEST_PRIVATE_KEY" \
        -e "${var}=maybe"
done
pass "other invalid environments rejected"

echo "All validation tests passed"
