#!/bin/sh
# Shared helpers for the d2ray Docker test suite.

TEST_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH= cd -- "$TEST_DIR/.." && pwd)"
DOCKER="${DOCKER:-docker}"
IMAGE="${IMAGE:-d2ray:test}"
TARGET_HOST="${TEST_TARGET_HOST:-www.cloudflare.com}"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

pass() {
    echo "ok - $*"
}

skip() {
    echo "skip: $*" >&2
    exit 77
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || fail "required command not found: $1"
}

require_docker() {
    require_cmd "$DOCKER"
    "$DOCKER" info >/dev/null 2>&1 || fail "$DOCKER is not usable"
}

require_image() {
    "$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1 \
        || fail "image $IMAGE not found; run test/1-build.sh first"
}

remove_container() {
    "$DOCKER" rm -f "$1" >/dev/null 2>&1 || true
}

wait_until() {
    description="$1"
    timeout_seconds="$2"
    shift 2
    printf '  %s ...' "$description"
    n=0
    while ! "$@" >/dev/null 2>&1; do
        n=$((n + 1))
        if [ "$n" -ge $((timeout_seconds * 2)) ]; then
            printf ' TIMEOUT\n'
            return 1
        fi
        printf '.'
        sleep 0.5
    done
    printf ' OK\n'
}

logs_have() {
    "$DOCKER" logs "$1" 2>&1 | grep -Fq -- "$2"
}

logs_lack() {
    ! "$DOCKER" logs "$1" 2>&1 | grep -Fq -- "$2"
}

container_status() {
    "$DOCKER" inspect -f '{{.State.Status}}' "$1" 2>/dev/null || true
}

container_exited() {
    [ "$(container_status "$1")" = "exited" ]
}

container_running() {
    [ "$(container_status "$1")" = "running" ]
}

container_pid() {
    container="$1"
    comm="$2"
    pattern="$3"
    "$DOCKER" exec "$container" sh -c '
        comm="$1"
        pattern="$2"
        for p in /proc/[0-9]*; do
            [ "$(cat "$p/comm" 2>/dev/null || true)" = "$comm" ] || continue
            cmd=$(tr "\0" " " < "$p/cmdline" 2>/dev/null || true)
            case "$cmd" in
                *"$pattern"*)
                    echo "${p#/proc/}"
                    break
                    ;;
            esac
        done
    ' sh "$comm" "$pattern"
}

container_process_uid() {
    "$DOCKER" exec "$1" sh -c '
        grep "^Uid:" "/proc/$1/status" | tr "\t" " " | cut -d" " -f2
    ' sh "$2"
}

container_port_open() {
    "$DOCKER" exec "$1" python3 - "$2" <<'PY'
import socket
import sys

sock = socket.socket()
sock.settimeout(0.5)
try:
    sock.connect(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(1)
finally:
    sock.close()
PY
}
