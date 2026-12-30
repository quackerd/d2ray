# d2ray End-to-End Test Plan

This plan validates the image build, `init.py` configuration rendering, s6-overlay
service supervision, Xray/REALITY behavior, routing and blocking rules, PROXY
protocol support, persistence, and shutdown behavior. It is implemented by the
numbered scripts in `test/` (see section 3).

## 1. Scope and test policy

- The end-to-end suite is split into numbered host-side scripts in `test/`, run
  with:

  ```sh
  sh test/run-all.sh
  ```

  The scripts drive `DOCKER` (default `docker`) and `IMAGE` (default
  `d2ray:test`), and are intended to run in a sandbox VM or local Docker host.
  The suite does not need self-signed certificate fixtures or other setup beyond a
  usable container runtime and outbound network access.
- CI does not run the full end-to-end suite. Like the `sonaive` workflow, CI runs
  only `test/syntax_check.py` against the freshly built image before publish, so
  upstream Xray breaking changes fail the build instead of pushing broken images.
- Each test script is broken into clearly labeled subtests (see section 3) so
  each case reports a stable label and independent result.
- Xray warnings and deprecations are treated as failures. The only known tolerated
  warning is the current REALITY warning about listening on non-443 ports, because
  d2ray always listens internally on port 8443.
- Runtime tests use a fresh REALITY key pair generated with `xray x25519`. Tests
  must never use the example key from `docker-compose.yml`.
- Tests require outbound network access for two things:
  - Resolving/connecting to `TARGET_HOST` (default `www.cloudflare.com`) for the
    REALITY certificate-spoofing check and client handshake.
  - Resolving blocked test destinations (`www.baidu.com`, `doubleclick.net`).
  `TEST_TARGET_HOST` may override the target host for the handshake/SNI checks.
- The allowed-traffic test uses a local HTTP server on `127.0.0.1:18080`, so
  successful proxying does not depend on an external HTTP destination.
- Tests must not persist or leak generated private keys outside the container's
  temporary/test volume. Shareable links and QR codes are intentionally printed by
  `init.py` and are part of its documented behavior.

## 2. Prerequisites and runtime harness

### 2.1 Host requirements

- Docker with `docker buildx` for image build tests.
- Network access for Alpine packages, Xray/geo-file downloads during image build,
  and the external destinations listed in section 1.
- No host `openssl` is required; REALITY keys are generated with the bundled
  `/opt/xray/xray` binary.

### 2.2 Image test environment

The in-container harness (`test/container.sh`) runs inside containers started by
`--entrypoint sh`, with the `test/` directory mounted read-only at `/test`. It
assumes:

- `/opt/init.py`, `/opt/xray/xray`, `/opt/xray/d2ray.json.in`, and
  `/opt/xray/d2ray-ip.json.in` present.
- `/etc/d2ray/logs` and `/etc/d2ray/certs` writable (created by the harness and by
  `s6/init/up`).
- `python3` with `jinja2`, `qrencode`, and the Xray binary available.
- `/test/container.sh` and the helper programs (`proxy_get.py`, `check_configs.py`,
  `check_cert_spoof.py`, `proxy_header_forwarder.py`, `http_fixture.py`) mounted at
  `/test`.
- `WORKDIR=$(mktemp -d)` for temporary keys, logs, client config, and helper
  output.
- A cleanup trap that kills all started processes, restores both `.json.in`
  templates, restores or removes the key file, and removes `WORKDIR`. This is
  required because `init.py` deletes `.in` files after rendering.

### 2.3 Common rendered-test environment

The `render` helper runs `init.py` with a clean environment (`env -i`) and:

```sh
HOST=example.com
PORT=443
TARGET_HOST="${TEST_TARGET_HOST:-www.cloudflare.com}"
TARGET_PORT=443
USERS=alice,bob
BLOCK_CN=<case value>
BLOCK_ADS=<case value>
BLOCK_LOCAL=<case value>
PROXY_PROTOCOL=<case value; default false>
PRIVATE_KEY=<generated test private key>
LOG_LEVEL=warning
```

Before each rendered case, restore both `/opt/xray/*.json.in` templates from the
backup copies in `WORKDIR`.

### 2.4 Runtime services and helpers

For each functional case, the harness starts:

1. Xray IP-audit process: `/opt/xray/xray run -c /opt/xray/d2ray-ip.json`
   listening on `127.0.0.1:1080` (SOCKS inbound) with its own logs
   `/etc/d2ray/logs/access_ip.log` and `error_ip.log`.
2. Xray main process: `/opt/xray/xray run -c /opt/xray/d2ray.json` listening on
   `[::]:8443` (VLESS + REALITY) with logs `/etc/d2ray/logs/access.log` and
   `error.log`.
3. Xray test client: SOCKS5 inbound on `127.0.0.1:1081`, VLESS outbound to
   `127.0.0.1:8443` (or a forwarded port in the PROXY-protocol case) using user
   `alice`, REALITY `serverName=TARGET_HOST`, and the generated public key.
4. Local HTTP fixture server on `127.0.0.1:18080` returning `ALLOWED_OK`.

Helper behavior:

- `wait_port` waits up to 10 seconds for a local TCP port.
- `wait_log_fixed` waits up to 30 seconds for a literal log substring.
- `test/proxy_get.py` performs a minimal SOCKS5 CONNECT and HTTP GET, because curl
  and openssl are not installed in the image.
- `expect_proxy_ok` requires a successful response containing `ALLOWED_OK`.
- `expect_proxy_fail` fails only if the blocked request returns `HTTP/1.1 200`.
- `test/check_cert_spoof.py` connects with TLS to `TARGET_HOST:443` and to
  `127.0.0.1:8443` and compares the presented DER certificate bytes.
- `test/proxy_header_forwarder.py` listens on `127.0.0.1:1082`, connects to
  `127.0.0.1:8443`, sends
  `PROXY TCP4 203.0.113.7 127.0.0.1 12345 8443\r\n`, then bidirectionally copies
  bytes.
- `test/http_fixture.py` serves `ALLOWED_OK` on `127.0.0.1:18080`.
- `test/check_configs.py` validates the rendered routing, block outbound, firewall
  rule, PROXY protocol sockopt, users, and REALITY settings.

## 3. Per-case suite layout and subtest labels

The suite follows the sonaive layout: independent numbered scripts plus shared
helpers. `test/run-all.sh` runs them in numeric order and aggregates results.

- `test/common.sh` — host-side Docker, wait, log, process, and port helpers
- `test/container.sh` — in-container `render`, service, proxy, and cleanup helpers
- `test/proxy_get.py`, `test/check_configs.py`, `test/check_cert_spoof.py`,
  `test/proxy_header_forwarder.py`, `test/http_fixture.py` — helper programs
  mounted into containers
- `test/1-build.sh` — 4.1/4.2 build and image contents
- `test/2-s6-compile.sh` — 4.3 s6 service definitions and compile
- `test/3-init-config.sh` — 5.1-5.7 `init.py` rendering, links, keys, flags,
  variables, and validation
- `test/4-runtime.sh` — 6.1-6.7 runtime Xray/REALITY/routing/PROXY tests
- `test/5-validation.sh` — 7.1-7.2 invalid container startup environments
- `test/6-s6-supervision.sh` — 8.1-8.3 s6 startup, crash recovery, shutdown
- `test/7-persistence.sh` — 8.4 persistence across restart
- `test/run-all.sh` — run numbered scripts in order and aggregate pass/fail/skip
- `test/syntax_check.py` — standalone upstream compatibility guard for CI
  (section 4.4)

Set `DOCKER` to use an alternative container runtime (for example
`DOCKER=podman`), `IMAGE` to test a different image tag, `BUILD_CMD` to override
the build command, `SKIP_BUILD=1` to skip the build in `1-build.sh`,
`TEST_TARGET_HOST` to override the REALITY target host, and `TEST_NETWORK=host`
to run `4-runtime.sh` with host networking when nested bridge networking is not
available (for example inside a sandbox VM).

Each script prints labels in the form:

```text
== 5.1 default config rendering ==
ok - default config rendering
```

On failure it prints `FAIL: ...` and exits non-zero. `run-all.sh` wraps each
script with `===== 3-init-config.sh =====` and `PASS 3-init-config.sh` or
`FAIL 3-init-config.sh (exit N)`.

Subtest labels and script mapping:

| Label | Subtest | Script |
| --- | --- | --- |
| 4.1 | Build image | `1-build.sh` |
| 4.2 | Image contents and build prerequisites | `1-build.sh` |
| 4.3 | s6 service definitions and compile | `2-s6-compile.sh` |
| 5.1 | Default config rendering | `3-init-config.sh` |
| 5.2 | Shareable links and QR codes | `3-init-config.sh` |
| 5.3 | Key generation and reuse | `3-init-config.sh` |
| 5.4 | `PROXY_PROTOCOL` rendering | `3-init-config.sh` |
| 5.5 | Block flag rendering | `3-init-config.sh` |
| 5.6 | Port, target, and log variables | `3-init-config.sh` |
| 5.7 | Environment validation failures | `3-init-config.sh` |
| 6.1 | Runtime harness startup and cleanup | `4-runtime.sh` |
| 6.2 | Blocking enabled, local allowed | `4-runtime.sh` |
| 6.3 | REALITY certificate handshake | `4-runtime.sh` |
| 6.4 | Local blocking enabled | `4-runtime.sh` |
| 6.5 | PROXY protocol real client IP | `4-runtime.sh` |
| 6.6 | Service lifecycle and cleanup | `4-runtime.sh` |
| 6.7 | Deprecated-configuration regression | `4-runtime.sh` |
| 7.1 | Invalid `PROXY_PROTOCOL` rejected | `3-init-config.sh`, `5-validation.sh` |
| 7.2 | Other invalid environments rejected | `3-init-config.sh`, `5-validation.sh` |
| 8.1 | s6 startup ordering | `6-s6-supervision.sh` |
| 8.2 | Crash recovery and no restart loop | `6-s6-supervision.sh` |
| 8.3 | Graceful shutdown | `6-s6-supervision.sh` |
| 8.4 | Persistence across restart | `7-persistence.sh` |

Subtests that change rendered files restore both `.json.in` templates before
rendering. Runtime subtests stop their Xray processes and must not leave
listeners on 1080, 1081, 1082, or 8443; the local HTTP fixture on 18080 is killed
by the container cleanup trap. The standalone `test/syntax_check.py` guard is
intentionally kept out of the numbered suite and runs as the CI syntax-check step
before image publish.

## 4. Build and image tests

### 4.1 Local build

`test/1-build.sh` builds the image with `$DOCKER build --network host -t
$IMAGE .` (override with `BUILD_CMD`, or set `SKIP_BUILD=1` to test an existing
image). Equivalent standalone command:

```sh
docker buildx build --platform linux/amd64 --load -t d2ray:test .
```

Expected:

- Build succeeds using `alpine:latest`.
- Alpine packages installed: `python3`, `py3-jinja2`, `libqrencode-tools`,
  `s6-overlay`.
- Latest Xray Linux 64-bit archive is downloaded and unpacked to `/opt/xray`;
  `/opt/xray/XRAY_VERSION` exists.
- `geoip.dat` and `geosite.dat` are downloaded to `/opt/xray`.
- The image has the `docker` user/group with uid/gid 1000.
- `/opt/xray` is owned by `docker:docker`.
- `/etc/d2ray` is declared as a volume.
- `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` is set so a failed `init` oneshot exits the
  container non-zero.
- Entrypoint is `/init` (s6-overlay).

### 4.2 Image contents

Run inside a fresh image (`test/1-build.sh` performs these checks automatically):

```sh
docker run --rm --entrypoint sh d2ray:test -c '
  set -eu
  test -x /init
  test -f /opt/init.py
  test -f /opt/xray/d2ray.json.in
  test -f /opt/xray/d2ray-ip.json.in
  test -x /opt/xray/xray
  test -f /opt/xray/XRAY_VERSION
  test -f /opt/xray/geoip.dat
  test -f /opt/xray/geosite.dat
  test -f /etc/s6-overlay/s6-rc.d/init/type
  test -x /etc/s6-overlay/s6-rc.d/init/up
  test -f /etc/s6-overlay/s6-rc.d/xray/type
  test -x /etc/s6-overlay/s6-rc.d/xray/run
  test -f /etc/s6-overlay/s6-rc.d/xray-ip/type
  test -x /etc/s6-overlay/s6-rc.d/xray-ip/run
  test -f /etc/s6-overlay/s6-rc.d/user/contents.d/xray
  test -f /etc/s6-overlay/s6-rc.d/user/contents.d/xray-ip
  test -f /etc/s6-overlay/s6-rc.d/xray/dependencies
  test -f /etc/s6-overlay/s6-rc.d/xray-ip/dependencies
  python3 -c "import jinja2"
  command -v qrencode >/dev/null
  /opt/xray/xray version
  /opt/xray/xray x25519
  echo "image contents OK"
'
```

Expected:

- All checks pass.
- `xray version` exits 0 and prints a version string.
- `xray x25519` prints both `PrivateKey:` and `Password (PublicKey):`.
- Fresh image still contains both `.json.in` templates (they are only rendered and
  deleted at container initialization).

### 4.3 s6 service definitions

Expected static/compiled configuration:

- `s6/init/type` is a oneshot.
- `s6/xray-ip/dependencies` contains `init`.
- `s6/xray/dependencies` contains `init` and `xray-ip`.
- Both `xray` and `xray-ip` are listed in
  `/etc/s6-overlay/s6-rc.d/user/contents.d`.
- `s6-rc-compile` succeeds for the image's s6 database and contains `init`,
  `xray-ip`, and `xray`; the test stages the legacy `s6-rc.d/user` contents into
  the current `user-bundles.d` layout for compilation.
- `init` creates `/etc/d2ray/logs` and `/etc/d2ray/certs`, removes
  `/etc/d2ray/users`, chowns `/etc/d2ray` to `docker:docker`, and runs `init.py`
  as user `docker`.
- Both Xray service run scripts use `s6-setuidgid docker` and pass `-c` with the
  correct rendered config path.

### 4.4 Template syntax matrix check (`test/syntax_check.py`)

`test/syntax_check.py` is the upstream-compatibility guard and is intentionally
kept out of the numbered end-to-end suite. CI runs it as its only test step,
against the freshly built image and before publish. It renders both
`d2ray.json.in` and `d2ray-ip.json.in` across an environment matrix and asks the
upstream Xray binary to validate every rendered config with `xray run -test`.
Xray is never started and no network traffic is sent.

Run inside the built image:

```sh
docker run --rm --network none -i --entrypoint python3 d2ray:test - < test/syntax_check.py
```

Or directly from a checkout with `XRAY_BIN` pointing at an Xray binary:

```sh
XRAY_BIN=/path/to/xray python3 test/syntax_check.py
```

Matrix coverage:

- `HOST` values: `example.com`, `sub.example.com`, `localhost`.
- `PORT` values: `443`, `8443`.
- `TARGET_HOST` values: `www.cloudflare.com`, `example.org`.
- `TARGET_PORT` values: `443`, `8443` (cycled across host/port cases).
- `LOG_LEVEL` values: `debug`, `info`, `warning`, `error`, `none`.
- Every combination of `BLOCK_CN`, `BLOCK_ADS`, and `BLOCK_LOCAL` as
  true/false.
- One-user and two-user `USERS` lists.
- `PROXY_PROTOCOL` true and false.
- Both templates for every case (58 checks total).

Expected:

- Every rendered config exits 0 under `xray run -test`.
- No output line contains `[warning]` or `deprecated`, except the known
  `REALITY: Listening on non-443 ports` warning.
- On failure, the script prints the failing label, the rendered config, and the
  Xray output to stderr, then exits non-zero (stopping after five failures).
- On success, it prints `All 58 syntax checks passed` and exits 0.
- `--template-dir` / `D2RAY_TEMPLATE_DIR` and `--xray` / `XRAY_BIN` allow
  overriding discovery defaults (`/opt/xray`, repo `opt/xray`, `xray` on PATH).
- If `geoip.dat` and `geosite.dat` are present next to the Xray binary or in the
  template directory, `XRAY_LOCATION_ASSET` is set for the test subprocess.

## 5. `init.py` configuration tests

### 5.1 Default config rendering

Environment from section 2.3 with `BLOCK_CN=true`, `BLOCK_ADS=true`,
`BLOCK_LOCAL=true`, `PROXY_PROTOCOL=false`.

Expected:

- `init.py` exits 0 and prints:
  - `Initializing d2ray...`
  - `Configuration:` including `HOST: example.com`, `PORT: 443`,
    `TARGET_PORT: 443`, `TARGET_HOST: ...`, `BLOCK_CN: True`,
    `BLOCK_ADS: True`, `BLOCK_LOCAL: True`, `PROXY_PROTOCOL: False`,
    `LOG_LEVEL: warning`, `USERS: alice, bob`, and `PUBLIC_KEY: ...`.
  - `Processing config files...`, `Processed template ...`,
    `Generating shareable links...`, and `Initialization completed.`
- `/opt/xray/d2ray.json` and `/opt/xray/d2ray-ip.json` exist and are valid JSON.
- Both `.json.in` templates were removed after rendering.
- Main config contains:
  - VLESS inbound listening on `::` port `8443`.
  - Clients for `alice` and `bob` with `flow: xtls-rprx-vision`.
  - REALITY target `TARGET_HOST:TARGET_PORT`, `serverNames` containing
    `TARGET_HOST`, generated `privateKey`, `shortIds: [""]`.
  - `sockopt.tcpFastOpen: true`.
  - `sockopt.acceptProxyProtocol` absent when `PROXY_PROTOCOL` is false.
  - Routing rule blocking `geosite:category-ads-all` to `block`.
  - Routing rule sending `geosite:google`, `microsoft`, `apple`, `telegram`,
    `github`, `mozilla` to `ip-audit`.
  - Routing rule blocking `geosite:cn` to `block`.
  - Fallback `tcp,udp` rule to `ip-audit`.
  - `ip-audit` SOCKS outbound to `127.0.0.1:1080`.
  - `block` outbound using `freedom` with firewall action `block`, `delay: "0"`,
    and `logLevel: "none"`.
  - No deprecated `blackhole` outbound.
- IP-audit config contains:
  - SOCKS inbound tag `ipaudit-in` on `127.0.0.1:1080`, `auth: noauth`,
    `udp: true`.
  - `direct` freedom outbound.
  - `block` freedom firewall outbound as above.
  - `geoip:private` block rule when `BLOCK_LOCAL=true`.
  - `geoip:telegram` direct rule.
  - `geoip:cn` block rule when `BLOCK_CN=true`.
  - Fallback `tcp,udp` direct rule.

### 5.2 Shareable links and QR codes

For each user (`alice`, `bob`):

- `/etc/d2ray/users/<user>/link.txt` exists and contains a `vless://` link:
  - Host is `HOST`, port is `PORT` (not the internal 8443), query includes
    `type=tcp`, `flow=xtls-rprx-vision`, `security=reality`,
    `sni=<TARGET_HOST>`, `fp=chrome`, `pbk=<PUBLIC_KEY>`, `tfo=1`, and the URL
    fragment is the URL-quoted `HOST`.
  - User is URL-quoted.
- `/etc/d2ray/users/<user>/qrcode.png` exists and is non-empty.
- `init.py` stdout prints the link and ANSI QR output for each user.

Additional coverage in `3-init-config.sh`:

- A user containing URL-significant characters (`alice@example`) is
  percent-encoded in the link (`alice%40example`), and link/QR generation still
  succeeds.
- Links use `PUBLIC_KEY` derived from `PRIVATE_KEY`.
- `HOST` with special characters being URL-quoted in the fragment remains a
  useful future expansion.

### 5.3 Key generation and reuse

- With `PRIVATE_KEY` provided:
  - `init.py` does not generate a new key; rendered REALITY `privateKey` equals
    the provided value; printed `PUBLIC_KEY` matches `xray x25519 -i`.
- With `PRIVATE_KEY` unset and `/etc/d2ray/certs/keys` absent:
  - `init.py` logs `Private key not provided.` and
    `Key file /etc/d2ray/certs/keys not found. Generating new keys...`.
  - `/etc/d2ray/certs/keys` is created containing the private key.
  - `PUBLIC_KEY` is derived and printed.
- With `PRIVATE_KEY` unset and `/etc/d2ray/certs/keys` present:
  - `init.py` logs `Reading from key file /etc/d2ray/certs/keys ...`.
  - The existing key is reused and the same public key is derived.

### 5.4 `PROXY_PROTOCOL` rendering

- `PROXY_PROTOCOL=true`:
  - `init.py` exits 0 and logs `PROXY_PROTOCOL: True`.
  - Main config `inbounds[0].streamSettings.sockopt` contains
    `"acceptProxyProtocol": true` alongside `"tcpFastOpen": true`.
  - IP-audit config is unchanged (no `acceptProxyProtocol`).
  - `xray run -test` accepts the config.
- `PROXY_PROTOCOL=false` or unset:
  - Logs `PROXY_PROTOCOL: False`.
  - No `acceptProxyProtocol` key appears in either rendered config.
- `PROXY_PROTOCOL` parsing is strict:
  - `true`/`TRUE` and surrounding whitespace are accepted as true.
  - `false`, empty, or whitespace-only are accepted as false.
  - Any other value fails before rendering (see 7.1).

### 5.5 Block flag rendering

- `BLOCK_CN=true` adds `geosite:cn` block rule in main config and `geoip:cn`
  block rule in IP-audit config; `BLOCK_CN=false` omits them.
- `BLOCK_ADS=true` adds `geosite:category-ads-all` block rule; `BLOCK_ADS=false`
  omits it.
- `BLOCK_LOCAL=true` adds `geoip:private` block rule in IP-audit config;
  `BLOCK_LOCAL=false` omits it.
- `BLOCK_CN`, `BLOCK_ADS`, `BLOCK_LOCAL`, and `PROXY_PROTOCOL` all use the same
  strict `_parse_bool` parser: `true`/`TRUE` with surrounding whitespace are
  accepted as true; `false`, empty, or whitespace-only are accepted as false; any
  other value fails before rendering with
  `Invalid <NAME> value "<value>". Use "true" or "false".`

### 5.6 Port, target, and log variables

- `PORT` affects only the shareable link port; internal inbound remains 8443.
- `TARGET_HOST` and `TARGET_PORT` render into REALITY target, `serverNames`, and
  shareable-link `sni`.
- `LOG_LEVEL` renders into both configs' `log.loglevel`.
- `TARGET_PORT` defaults to 443 when unset; `PORT` defaults to 443; `LOG_LEVEL`
  defaults to `warning`.

### 5.7 Environment validation

Run `init.py` with a clean environment and expect non-zero exit and the stated
message or error type:

| Case | Change | Expected |
| --- | --- | --- |
| Missing `HOST` | omit `HOST` | `Missing required environment variable "HOST".` |
| Missing `TARGET_HOST` | omit `TARGET_HOST` | `Missing required environment variable "TARGET_HOST".` |
| Missing `USERS` | omit `USERS` | `Missing required environment variable "USERS".` |
| Invalid `PORT` | `PORT=abc` | non-zero exit (Python `ValueError`) |
| Invalid `TARGET_PORT` | `TARGET_PORT=abc` | non-zero exit (Python `ValueError`) |
| Invalid `PROXY_PROTOCOL` | `PROXY_PROTOCOL=maybe` | `Invalid PROXY_PROTOCOL value "maybe". Use "true" or "false".` |
| Invalid `PROXY_PROTOCOL` (mixed/whitespace) | `PROXY_PROTOCOL=" true "` / `"false"` | accepted; true/false respectively |
| Invalid `PROXY_PROTOCOL` (other) | `PROXY_PROTOCOL=1`, `yes`, `on` | non-zero with invalid-value message |
| Invalid `BLOCK_CN` | `BLOCK_CN=maybe` | `Invalid BLOCK_CN value "maybe". Use "true" or "false".` |
| Invalid `BLOCK_ADS` | `BLOCK_ADS=maybe` | `Invalid BLOCK_ADS value "maybe". Use "true" or "false".` |
| Invalid `BLOCK_LOCAL` | `BLOCK_LOCAL=maybe` | `Invalid BLOCK_LOCAL value "maybe". Use "true" or "false".` |

## 6. Runtime functional tests

These subtests run in `test/4-runtime.sh` in a container with network access
(bridge by default, or host networking with `TEST_NETWORK=host`) and `test/`
mounted at `/test:ro`. For each functional case the harness clears
`/etc/d2ray/logs/access.log`, `error.log`, `access_ip.log`, and `error_ip.log`,
starts `d2ray-ip.json`, `d2ray.json`, and the test client, waits for ports 1080,
8443, and 1081, and stops them afterward. Cleanup restores both `.json.in`
templates even if a subtest fails.

### 6.1 Runtime harness startup and cleanup

Render the default config (`BLOCK_CN=true`, `BLOCK_ADS=true`,
`BLOCK_LOCAL=false`, `PROXY_PROTOCOL=false`), start services, require an allowed
proxied request to `127.0.0.1:18080` returning `ALLOWED_OK`, stop services, and
verify ports 1080, 8443, and 1081 close.

### 6.2 Blocking enabled, local allowed

Render with `BLOCK_CN=true`, `BLOCK_ADS=true`, `BLOCK_LOCAL=false`,
`PROXY_PROTOCOL=false`.

Expected:

- Allowed proxied request through the VLESS client to `127.0.0.1:18080` succeeds
  and returns `ALLOWED_OK`.
- Request to `www.baidu.com:80` does not return `HTTP/1.1 200`, and
  `/etc/d2ray/logs/access.log` eventually contains
  `www.baidu.com:80 [block]`.
- Request to `doubleclick.net:80` does not return `HTTP/1.1 200`, and
  `/etc/d2ray/logs/access.log` eventually contains
  `doubleclick.net:80 [block]`.
- Services remain running for the next subtest.

### 6.3 REALITY certificate handshake

With the services from 6.2 running, `test/check_cert_spoof.py` fetches the DER
certificate from `TARGET_HOST:443` using Python `ssl` with
`server_hostname=TARGET_HOST` and verification disabled, then fetches the DER
certificate from `127.0.0.1:8443` with the same `server_hostname`, and requires
them to be byte-identical. The failure message includes SHA-256 of both
certificates. Services are stopped after this subtest.

Expected:

- Certificates match, proving REALITY fallback presents the target site's
  certificate for unauthenticated probes.

### 6.4 Local blocking enabled

Render with `BLOCK_CN=false`, `BLOCK_ADS=false`, `BLOCK_LOCAL=true`,
`PROXY_PROTOCOL=false`.

Expected:

- Request to `127.0.0.1:18080` does not return `HTTP/1.1 200`.
- `/etc/d2ray/logs/access_ip.log` eventually contains `127.0.0.1:18080`.
- The IP-audit log entry is routed to the `block` outbound (the log contains
  `block`), proving `geoip:private` blocking happens in `d2ray-ip.json`.

### 6.5 PROXY protocol real client IP

Render with `BLOCK_CN=true`, `BLOCK_ADS=true`, `BLOCK_LOCAL=false`,
`PROXY_PROTOCOL=true`.

Harness:

- Start `test/proxy_header_forwarder.py` on `127.0.0.1:1082` forwarding to
  `127.0.0.1:8443` and prepending
  `PROXY TCP4 203.0.113.7 127.0.0.1 12345 8443\r\n`.
- Start the VLESS test client with outbound port `1082` instead of `8443`.

Expected:

- Allowed proxied request through the client to `127.0.0.1:18080` succeeds and
  returns `ALLOWED_OK`.
- `/etc/d2ray/logs/access.log` eventually contains the forwarded real client IP
  `203.0.113.7`.
- The rendered main config contains `"acceptProxyProtocol": true`.

Planned expansions:

- Direct connection to `127.0.0.1:8443` without a PROXY header fails (or is
  rejected) when `PROXY_PROTOCOL=true`.
- PROXY protocol v2 header is also accepted, if supported by the bundled Xray
  version.
- With `PROXY_PROTOCOL=false`, a connection that prepends a PROXY header is not
  treated as a valid REALITY handshake.

### 6.6 Service lifecycle and cleanup

After the last `stop_services`, verify ports 1080, 8443, 1081, and 1082 are no
longer listening.

### 6.7 Deprecated-configuration regression

Render the default config and check the rendered configs.

Expected:

- Both rendered configs pass `xray run -test -c <config>`.
- Output contains no `[warning]` and no `deprecated` lines, after excluding the
  known `REALITY: Listening on non-443 ports` warning.
- `test/check_configs.py` confirms blocking uses `freedom` with a `firewall` rule
  and no deprecated `blackhole` outbound remains.

## 7. Validation and failure behavior

### 7.1 Invalid `PROXY_PROTOCOL`

Covered at two levels:

- `3-init-config.sh` (5.7) runs `init.py` directly with valid `HOST`,
  `TARGET_HOST`, `USERS`, and `PRIVATE_KEY` but `PROXY_PROTOCOL=maybe` (and `1`,
  `yes`, `on`). Expected: non-zero exit, output contains exactly
  `Invalid PROXY_PROTOCOL value "maybe". Use "true" or "false".`, and no
  rendered config is left from this invocation.
- `5-validation.sh` starts the container with the default `/init` entrypoint and
  each invalid value. Expected: `init` s6 oneshot fails, the container exits
  non-zero within 30 seconds, and the error text appears in container logs.

### 7.2 Other invalid environments

- `3-init-config.sh` (5.7) covers missing `HOST`, `TARGET_HOST`, and `USERS`,
  plus invalid numeric `PORT` and `TARGET_PORT` (`ValueError`).
- `5-validation.sh` covers the same missing required variables, invalid numeric
  ports, and invalid boolean flags (`BLOCK_CN`, `BLOCK_ADS`, `BLOCK_LOCAL`,
  `PROXY_PROTOCOL`) at container startup, verifying the container exits non-zero
  and the expected error appears in container logs.

## 8. s6 supervision and persistence tests

### 8.1 Startup ordering

`test/6-s6-supervision.sh` starts the container with its default `/init`
entrypoint, `--network none`, `TARGET_HOST=localhost`, and a fixed test key.
Dependency ordering is enforced by the s6 definitions checked in 4.3.

Expected:

- `init` oneshot completes and logs `Initialization completed.`.
- `xray-ip` and `xray` processes are both running with distinct PIDs.
- Both services run as user `docker` (uid 1000).
- Processes listen on 1080 (loopback) and 8443 (all interfaces).

### 8.2 Crash recovery

- Kill the `xray` process inside the running container; s6 restarts it with a
  new PID, the 8443 listener recovers, and `xray-ip` is not restarted.
- Kill the `xray-ip` process; s6 restarts it with a new PID, the 1080 listener
  recovers, and `xray` is not restarted.
- Wait briefly and verify neither service enters a restart loop.

### 8.3 Graceful shutdown

- `docker stop -t 10 <container>` exits promptly.
- s6 stops both Xray services cleanly.
- Logs contain no Python tracebacks.

### 8.4 Persistence across restart

`test/7-persistence.sh` mounts a host directory at `/etc/d2ray` and starts the
container with no `PRIVATE_KEY`:

1. First run generates and persists the key, renders links, and starts services.
2. A stale marker is placed in `/etc/d2ray/users`, then the container is stopped
   and restarted on the same volume with a different `PORT`.

Expected:

- `/etc/d2ray/certs/keys` persists and is reused (same key and public key).
- The second run logs `Reading from key file /etc/d2ray/certs/keys ...`.
- `/etc/d2ray/logs` persists.
- `/etc/d2ray/users` is regenerated each start (stale marker removed; link uses
  the new `PORT`).
- Rendered configs are regenerated from current environment values and still use
  the persisted private key.

## 9. Logging and observability checks

- `init.py` logs configuration values, including `PROXY_PROTOCOL`, and the public
  key, but never prints `PRIVATE_KEY`.
- `init.py` intentionally prints shareable links and QR codes containing user
  names; do not treat that as a secret leak, but do not add extra secret logging.
- Xray writes main and IP-audit access/error logs under `/etc/d2ray/logs` using
  the configured `LOG_LEVEL`.
- Blocked requests appear in access logs with the `[block]` outbound tag.
- Tests assert no unexpected Xray warnings/deprecations.
- On failure, tests print the relevant init/Xray log to stderr for diagnosis.

## 10. CI / Forgejo workflow checks

Review `.forgejo/workflows/build.yml`:

- Triggers on pushes to `master`, weekly schedule (`0 0 * * 6`), and manual
  dispatch.
- Paths ignored: `README.md`, `docker-compose.yml`, `LICENSE`.
- Build step builds the image as `d2ray:test` with `load: true` and `pull: true`.
- Syntax check step runs the upstream-compatibility guard inside the freshly built
  image before publish:
  `docker run --rm --network none -i --entrypoint python3 d2ray:test - < test/syntax_check.py`.
- The full end-to-end suite (`sh test/run-all.sh`) is intentionally not run in
  CI; it is intended for a sandbox VM or local Docker host with network access.
- Publish step pushes `ghcr.io/quackerd/d2ray:latest` on success.
- Obliteration action runs with `if: always()`.

## 11. Exit criteria

All of the following must hold:

- [ ] Image builds with Alpine `s6-overlay`, Python 3, `py3-jinja2`,
      `libqrencode-tools`, latest Xray, `geoip.dat`, and `geosite.dat`.
- [ ] Image contains `init`, `xray`, and `xray-ip` s6 services with correct
      dependencies and user bundle membership.
- [ ] `init.py` validates required env vars and `PROXY_PROTOCOL`, renders both
      Xray configs, generates shareable links and QR codes, and handles key
      generation/reuse.
- [ ] `PROXY_PROTOCOL=true` renders `acceptProxyProtocol: true` on the main
      inbound; false/unset leaves it absent; invalid values fail startup.
- [ ] Both rendered configs pass `xray run -test` with no warnings/deprecations
      other than the known REALITY non-443 warning.
- [ ] `test/syntax_check.py` passes all 58 matrix checks against the image's
      bundled latest Xray binary, and the CI syntax-check step runs before image
      publish so upstream breaking changes fail the build.
- [ ] Blocking outbounds use `freedom` with a `firewall` block rule and no
      deprecated `blackhole` outbound remains.
- [ ] Allowed proxied traffic succeeds through the VLESS/REALITY client.
- [ ] `BLOCK_CN` and `BLOCK_ADS` block matching traffic and log `[block]`.
- [ ] `BLOCK_LOCAL` blocks private/local destinations through `d2ray-ip.json`.
- [ ] REALITY presents the target host's certificate for unauthenticated TLS.
- [ ] With `PROXY_PROTOCOL=true`, a PROXY v1 header's source IP appears in Xray
      access logs and traffic succeeds through the forwarder.
- [ ] Invalid `PROXY_PROTOCOL` is rejected with the exact error message.
- [ ] s6 starts services in order, recovers crashes, and shuts down cleanly.
- [ ] Persistent `/etc/d2ray` data (key/logs) survives restart while `users` is
      regenerated.
- [ ] `sh test/run-all.sh` runs the numbered scripts from section 3 and prints a
      clear pass/fail result for each script and subtest.
