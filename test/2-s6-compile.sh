#!/bin/sh
# Validate s6 service definitions, dependencies, and the compiled service db.
set -eu

. "$(dirname "$0")/common.sh"

require_docker
require_image

echo "== 4.3 s6 service definitions and compile =="
"$DOCKER" run --rm --network none --entrypoint sh "$IMAGE" -c '
  set -eu

  test "$(cat /etc/s6-overlay/s6-rc.d/init/type)" = "oneshot"
  test "$(cat /etc/s6-overlay/s6-rc.d/xray/type)" = "longrun"
  test "$(cat /etc/s6-overlay/s6-rc.d/xray-ip/type)" = "longrun"

  case "$(cat /etc/s6-overlay/s6-rc.d/xray-ip/dependencies)" in
      *init*) ;;
      *) echo "xray-ip does not depend on init" >&2; exit 1 ;;
  esac
  xray_deps="$(cat /etc/s6-overlay/s6-rc.d/xray/dependencies)"
  case "$xray_deps" in
      *init*) ;;
      *) echo "xray does not depend on init" >&2; exit 1 ;;
  esac
  case "$xray_deps" in
      *xray-ip*) ;;
      *) echo "xray does not depend on xray-ip" >&2; exit 1 ;;
  esac

  grep -Fq "python3 /opt/init.py" /etc/s6-overlay/s6-rc.d/init/up
  grep -Fq "s6-setuidgid docker" /etc/s6-overlay/s6-rc.d/init/up
  grep -Fq "/opt/xray/xray" /etc/s6-overlay/s6-rc.d/xray/run
  grep -Fq "d2ray.json" /etc/s6-overlay/s6-rc.d/xray/run
  grep -Fq "s6-setuidgid docker" /etc/s6-overlay/s6-rc.d/xray/run
  grep -Fq "/opt/xray/xray" /etc/s6-overlay/s6-rc.d/xray-ip/run
  grep -Fq "d2ray-ip.json" /etc/s6-overlay/s6-rc.d/xray-ip/run
  grep -Fq "s6-setuidgid docker" /etc/s6-overlay/s6-rc.d/xray-ip/run

  test -f /etc/s6-overlay/s6-rc.d/user/contents.d/xray
  test -f /etc/s6-overlay/s6-rc.d/user/contents.d/xray-ip

  # The image keeps the legacy user-bundle path inside s6-rc.d. Stage it in the
  # current user-bundles.d location so s6-rc-compile can validate the services.
  mkdir -p /tmp/compile/s6-rc.d
  for svc in init xray xray-ip; do
      cp -R "/etc/s6-overlay/s6-rc.d/$svc" "/tmp/compile/s6-rc.d/$svc"
  done
  cp -R /etc/s6-overlay/user-bundles.d /tmp/compile/user-bundles.d
  cp /etc/s6-overlay/s6-rc.d/user/contents.d/xray \
      /tmp/compile/user-bundles.d/user/contents.d/xray
  cp /etc/s6-overlay/s6-rc.d/user/contents.d/xray-ip \
      /tmp/compile/user-bundles.d/user/contents.d/xray-ip

  sources="$(ls -d /package/admin/s6-overlay-*/etc/s6-rc/sources 2>/dev/null | head -n 1 || true)"
  if [ -n "$sources" ]; then
      s6-rc-compile /tmp/db /tmp/compile/s6-rc.d \
          /tmp/compile/user-bundles.d "$sources"
  else
      s6-rc-compile /tmp/db /tmp/compile/s6-rc.d \
          /tmp/compile/user-bundles.d
  fi
  for service in init xray xray-ip; do
      grep -aq "$service" /tmp/db/db \
          || { echo "missing service in compiled db: $service" >&2; exit 1; }
  done
  echo "s6 compile OK"
'

pass "s6 service definitions and compile"
