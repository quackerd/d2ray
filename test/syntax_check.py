#!/usr/bin/env python3
"""Quick Xray config syntax check for d2ray.

Renders both Xray config templates with a matrix of environment values and asks
the upstream Xray binary to validate each result with `xray run -test`. Xray is
never started and no network traffic is sent.

Run inside the built image:

    docker run --rm --network none -i --entrypoint python3 d2ray:latest - < test/syntax_check.py

Or directly from a checkout with XRAY_BIN pointing at an Xray binary:

    XRAY_BIN=/path/to/xray python3 test/syntax_check.py
"""

import argparse
import itertools
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import jinja2

REPO_ROOT = Path(__file__).resolve().parent.parent

TEMPLATE_NAMES = ("d2ray.json.in", "d2ray-ip.json.in")
DEFAULT_TEMPLATE_DIR_CANDIDATES = (
    Path("/opt/xray"),
    REPO_ROOT / "opt" / "xray",
)
DEFAULT_XRAY_CANDIDATES = (
    Path("/opt/xray/xray"),
)

# Public test key only; never used for real traffic.
TEST_PRIVATE_KEY = "KE5MCI5e395fub55O1lsNPzvWw9nNAyCaecRSp3BvHg"

HOSTS = ("example.com", "sub.example.com", "localhost")
PORTS = ("443", "8443")
TARGET_HOSTS = ("www.cloudflare.com", "example.org")
TARGET_PORTS = ("443", "8443")
LOG_LEVELS = ("debug", "info", "warning", "error", "none")
BLOCK_VALUES = (True, False)
PROXY_PROTOCOLS = (False, True)
USER_BLOCKS = (
    ("alice",),
    ("alice", "bob"),
)

KNOWN_WARNING_PATTERNS = (
    re.compile(r"REALITY: Listening on non-443 ports", re.IGNORECASE),
)
WARNING_PATTERN = re.compile(r"\[warning\]|deprecated", re.IGNORECASE)


def resolve_template_dir(explicit: str | None) -> Path:
    if explicit:
        return Path(explicit)
    env = os.environ.get("D2RAY_TEMPLATE_DIR")
    if env:
        return Path(env)
    for candidate in DEFAULT_TEMPLATE_DIR_CANDIDATES:
        if all((candidate / name).is_file() for name in TEMPLATE_NAMES):
            return candidate
    raise SystemExit(
        "could not find d2ray templates; pass --template-dir or set "
        "D2RAY_TEMPLATE_DIR"
    )


def resolve_xray(explicit: str | None) -> Path:
    if explicit:
        return Path(explicit)
    env = os.environ.get("XRAY_BIN")
    if env:
        return Path(env)
    for candidate in DEFAULT_XRAY_CANDIDATES:
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate
    found = shutil.which("xray")
    if found:
        return Path(found)
    raise SystemExit("could not find xray; pass --xray or set XRAY_BIN")


def resolve_asset_dir(xray: Path, template_dir: Path) -> Path | None:
    env = os.environ.get("XRAY_LOCATION_ASSET")
    candidates = []
    if env:
        candidates.append(Path(env))
    candidates.extend(
        (
            xray.parent,
            Path("/opt/xray"),
            template_dir,
            REPO_ROOT / "opt" / "xray",
        )
    )
    for candidate in candidates:
        if (candidate / "geoip.dat").is_file() and (
            candidate / "geosite.dat"
        ).is_file():
            return candidate
    return None


def build_users(users: tuple[str, ...]) -> str:
    return ",\n".join(
        json.dumps(
            {
                "id": user_id,
                "flow": "xtls-rprx-vision",
            },
            separators=(",", ":"),
        )
        for user_id in users
    )


def base_values(**overrides: object) -> dict[str, object]:
    values: dict[str, object] = {
        "HOST": "example.com",
        "PORT": "443",
        "TARGET_HOST": "www.cloudflare.com",
        "TARGET_PORT": "443",
        "LOG_DIR": "",
        "LOG_LEVEL": "warning",
        "USERS": build_users(USER_BLOCKS[0]),
        "PRIVATE_KEY": TEST_PRIVATE_KEY,
        "BLOCK_CN": True,
        "BLOCK_ADS": True,
        "BLOCK_LOCAL": True,
        "PROXY_PROTOCOL": False,
    }
    values.update(overrides)
    return values


def build_cases() -> list[dict[str, object]]:
    cases: list[dict[str, object]] = []

    # Cover host/port/target combinations, cycling the remaining variables.
    for i, (host, port, target_host) in enumerate(
        itertools.product(HOSTS, PORTS, TARGET_HOSTS)
    ):
        cases.append(
            base_values(
                HOST=host,
                PORT=port,
                TARGET_HOST=target_host,
                TARGET_PORT=TARGET_PORTS[i % len(TARGET_PORTS)],
                LOG_LEVEL=LOG_LEVELS[i % len(LOG_LEVELS)],
                USERS=build_users(USER_BLOCKS[i % len(USER_BLOCKS)]),
            )
        )

    # Cover every log level explicitly.
    for log_level in LOG_LEVELS:
        cases.append(base_values(LOG_LEVEL=log_level))

    # Cover every BLOCK_CN/BLOCK_ADS/BLOCK_LOCAL combination.
    for block_cn, block_ads, block_local in itertools.product(
        BLOCK_VALUES, BLOCK_VALUES, BLOCK_VALUES
    ):
        cases.append(
            base_values(
                BLOCK_CN=block_cn,
                BLOCK_ADS=block_ads,
                BLOCK_LOCAL=block_local,
            )
        )

    # Cover user-list branches explicitly.
    for users in USER_BLOCKS:
        cases.append(base_values(USERS=build_users(users)))

    # Cover the PROXY protocol sockopt branches explicitly.
    for proxy_protocol in PROXY_PROTOCOLS:
        cases.append(base_values(PROXY_PROTOCOL=proxy_protocol))

    return cases


def run_xray(
    xray: Path,
    config_path: Path,
    workdir: Path,
    asset_dir: Path | None,
) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["HOME"] = str(workdir / "home")
    env["XDG_CONFIG_HOME"] = str(workdir / "config")
    env["XDG_DATA_HOME"] = str(workdir / "data")
    env["XDG_CACHE_HOME"] = str(workdir / "cache")
    if asset_dir is not None:
        env["XRAY_LOCATION_ASSET"] = str(asset_dir)
    return subprocess.run(
        [str(xray), "run", "-test", "-c", str(config_path)],
        capture_output=True,
        text=True,
        timeout=30,
        env=env,
        check=False,
    )


def has_unexpected_warning(output: str) -> bool:
    for line in output.splitlines():
        if any(pattern.search(line) for pattern in KNOWN_WARNING_PATTERNS):
            continue
        if WARNING_PATTERN.search(line):
            return True
    return False


def format_label(
    index: int, template_name: str, values: dict[str, object]
) -> str:
    keys = (
        "HOST",
        "PORT",
        "TARGET_HOST",
        "TARGET_PORT",
        "LOG_LEVEL",
        "BLOCK_CN",
        "BLOCK_ADS",
        "BLOCK_LOCAL",
        "PROXY_PROTOCOL",
    )
    return (
        f"case {index} {template_name}: "
        + " ".join(f"{key}={values[key]!r}" for key in keys)
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--template-dir",
        help="directory containing d2ray.json.in and d2ray-ip.json.in",
    )
    parser.add_argument("--xray", help="path to the Xray binary")
    args = parser.parse_args()

    template_dir = resolve_template_dir(args.template_dir)
    xray = resolve_xray(args.xray)

    if not xray.is_file() or not os.access(xray, os.X_OK):
        raise SystemExit(f"xray binary is not executable: {xray}")
    for name in TEMPLATE_NAMES:
        if not (template_dir / name).is_file():
            raise SystemExit(f"template not found: {template_dir / name}")

    asset_dir = resolve_asset_dir(xray, template_dir)
    templates = {
        name: jinja2.Template(
            (template_dir / name).read_text(encoding="utf-8")
        )
        for name in TEMPLATE_NAMES
    }
    cases = build_cases()
    failures = 0
    checks = 0

    with tempfile.TemporaryDirectory(prefix="d2ray-syntax-") as tmp:
        tmp_path = Path(tmp)
        for name in ("home", "config", "data", "cache", "logs"):
            (tmp_path / name).mkdir()

        for index, values in enumerate(cases, start=1):
            case_values = dict(values)
            case_values["LOG_DIR"] = str(tmp_path / "logs")
            for template_name in TEMPLATE_NAMES:
                checks += 1
                rendered = templates[template_name].render(**case_values)
                config_path = tmp_path / f"case-{index}-{template_name[:-3]}"
                config_path.write_text(rendered, encoding="utf-8")
                result = run_xray(xray, config_path, tmp_path, asset_dir)
                output = "\n".join(
                    part for part in (result.stdout, result.stderr) if part
                )
                label = format_label(index, template_name, case_values)

                if result.returncode != 0 or has_unexpected_warning(output):
                    failures += 1
                    print(f"FAIL: {label}", file=sys.stderr)
                    print(
                        f"--- rendered {template_name} ---", file=sys.stderr
                    )
                    print(rendered, file=sys.stderr)
                    print("--- xray output ---", file=sys.stderr)
                    if output.strip():
                        print(output, file=sys.stderr)
                    if failures >= 5:
                        print(
                            "too many failures; stopping", file=sys.stderr
                        )
                        return 1
                else:
                    print(f"ok - {label} [run -test]")

    if failures:
        print(f"{failures} syntax check(s) failed", file=sys.stderr)
        return 1
    print(f"All {checks} syntax checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
