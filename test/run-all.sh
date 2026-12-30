#!/bin/sh
# Run the d2ray test suite in numeric order.
set -u

suite_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

files="$(ls "$suite_dir" | grep -E '^[0-9]+-.*\.sh$' | sort -n)"

failed=0
for base in $files; do
    echo "===== $base ====="
    sh "$suite_dir/$base"
    rc=$?
    case "$rc" in
        0) echo "PASS $base" ;;
        77) echo "SKIP $base" ;;
        *) echo "FAIL $base (exit $rc)" >&2; failed=1 ;;
    esac
done

exit "$failed"
