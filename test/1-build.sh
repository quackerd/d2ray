#!/bin/sh
# Build the d2ray image and inspect its contents.
set -eu

. "$(dirname "$0")/common.sh"

require_docker

echo "== 4.1 build image =="
if [ "${SKIP_BUILD:-0}" != "1" ]; then
    build_cmd="${BUILD_CMD:-$DOCKER build}"
    # shellcheck disable=SC2086
    $build_cmd --network host -t "$IMAGE" "$ROOT"
fi
require_image
pass "build image"

echo "== 4.2 image contents and build prerequisites =="
"$DOCKER" run --rm --network none --entrypoint sh "$IMAGE" -c '
  set -eu
  for path in \
      /init /opt/init.py /opt/xray/xray /opt/xray/d2ray.json.in \
      /opt/xray/d2ray-ip.json.in /opt/xray/XRAY_VERSION \
      /opt/xray/geoip.dat /opt/xray/geosite.dat \
      /etc/s6-overlay/s6-rc.d/init/type \
      /etc/s6-overlay/s6-rc.d/init/up \
      /etc/s6-overlay/s6-rc.d/xray/type \
      /etc/s6-overlay/s6-rc.d/xray/run \
      /etc/s6-overlay/s6-rc.d/xray-ip/type \
      /etc/s6-overlay/s6-rc.d/xray-ip/run \
      /etc/s6-overlay/s6-rc.d/user/contents.d/xray \
      /etc/s6-overlay/s6-rc.d/user/contents.d/xray-ip \
      /etc/s6-overlay/s6-rc.d/xray/dependencies \
      /etc/s6-overlay/s6-rc.d/xray-ip/dependencies; do
    test -f "$path" || { echo "missing image file: $path" >&2; exit 1; }
  done
  test -x /init
  test -x /opt/xray/xray
  test -x /etc/s6-overlay/s6-rc.d/init/up
  test -x /etc/s6-overlay/s6-rc.d/xray/run
  test -x /etc/s6-overlay/s6-rc.d/xray-ip/run
  test -s /opt/xray/XRAY_VERSION
  test -s /opt/xray/geoip.dat
  test -s /opt/xray/geosite.dat
  test "$(id -u docker)" = "1000"
  test "$(id -g docker)" = "1000"
  test "$(stat -c "%u:%g" /opt/xray)" = "1000:1000"
  python3 -c "import jinja2"
  command -v qrencode >/dev/null
  /opt/xray/xray version >/dev/null
  /opt/xray/xray x25519 | grep -Fq "PrivateKey: "
  /opt/xray/xray x25519 | grep -Fq "Password (PublicKey): "
  echo "image contents OK"
'

pass "image contents and build prerequisites"
