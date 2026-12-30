import json
import os
import pathlib
import subprocess
import urllib.parse
from typing import Any

import jinja2

CONFIG_DIR = pathlib.Path("/etc/d2ray")
KEY_FILE = CONFIG_DIR.joinpath("certs/keys")
LOG_DIR = CONFIG_DIR.joinpath("logs")
QR_DIR = CONFIG_DIR.joinpath("users")

APP_DIR = pathlib.Path("/opt/xray")
XRAY_BIN = APP_DIR.joinpath("xray")
RULES_CN = APP_DIR.joinpath("rules_blockcn.json")
RULES_ADS = APP_DIR.joinpath("rules_blockads.json")


class d2args:
    host: str
    port: int
    target_port: int
    target_host: str
    block_cn: bool
    block_ads: bool
    block_local: bool
    proxy_protocol: bool
    log_level: str
    private_key: str
    public_key: str
    users: list[str]

    def __init__(self) -> None:
        self._from_env()

    @staticmethod
    def _get_env(name: str, default: str, required: bool = True) -> str:
        env = os.getenv(name)
        if env is None:
            if required:
                raise RuntimeError(f'Missing required environment variable "{name}".')
            else:
                return default
        return env

    @staticmethod
    def _parse_bool(name: str, value: str) -> bool:
        normalized = value.strip().lower()
        if normalized == "true":
            return True
        if normalized in ("false", ""):
            return False
        raise RuntimeError(
            f'Invalid {name} value "{value}". Use "true" or "false".'
        )

    @staticmethod
    def _parse_xray_x25519_output(stdout: str) -> tuple[str, str]:
        skey = None
        pkey = None
        lines = stdout.split("\n")
        if len(lines) < 2:
            raise RuntimeError(f'Unknown Xray output format:\n"{stdout}"\n')

        priv_key_hdr = "PrivateKey: "
        pub_key_hdr = "Password (PublicKey): "
        for line in lines:
            if line.startswith(priv_key_hdr):
                skey = line[len(priv_key_hdr) :]
            elif line.startswith(pub_key_hdr):
                pkey = line[len(pub_key_hdr) :]
        if (skey is None) or (pkey is None):
            raise RuntimeError(f'Unable to extract private or public key from Xray output:\n{stdout}\n')
        return (skey.strip(), pkey.strip())

    def _from_env(self) -> None:
        self.host = self._get_env("HOST", default="")
        self.target_host = self._get_env("TARGET_HOST", default="")
        self.users = self._get_env("USERS", default="").split(",")

        self.port = int(self._get_env("PORT", default="443", required=False))
        self.target_port = int(
            self._get_env("TARGET_PORT", default="443", required=False)
        )
        self.log_level = self._get_env("LOG_LEVEL", default="warning", required=False)

        self.private_key = self._get_env("PRIVATE_KEY", default="", required=False)
        if len(self.private_key) == 0:
            print("Private key not provided.")
            if not KEY_FILE.exists():
                print(f"Key file {KEY_FILE} not found. Generating new keys...")
                self.private_key, _ = self._parse_xray_x25519_output(
                    subprocess.check_output(f"{XRAY_BIN} x25519", shell=True).decode()
                )
                with open(KEY_FILE, "w") as f:
                    f.write(self.private_key)
            else:
                print(f"Reading from key file {KEY_FILE} ...")
                with open(KEY_FILE, "r") as f:
                    self.private_key = f.read().strip()

        _, self.public_key = self._parse_xray_x25519_output(
            subprocess.check_output(
                f"{XRAY_BIN} x25519 -i {self.private_key}", shell=True
            ).decode()
        )

        self.block_cn = self._parse_bool(
            "BLOCK_CN", self._get_env("BLOCK_CN", default="true", required=False)
        )
        self.block_ads = self._parse_bool(
            "BLOCK_ADS", self._get_env("BLOCK_ADS", default="true", required=False)
        )
        self.block_local = self._parse_bool(
            "BLOCK_LOCAL", self._get_env("BLOCK_LOCAL", default="true", required=False)
        )
        self.proxy_protocol = self._parse_bool(
            "PROXY_PROTOCOL", self._get_env("PROXY_PROTOCOL", default="false", required=False)
        )

    def __str__(self) -> str:
        ret = (
            f"HOST: {self.host}\n"
            f"PORT: {self.port}\n"
            f"TARGET_PORT: {self.target_port}\n"
            f"TARGET_HOST: {self.target_host}\n"
            f"BLOCK_CN: {self.block_cn}\n"
            f"BLOCK_ADS: {self.block_ads}\n"
            f"BLOCK_LOCAL: {self.block_local}\n"
            f"PROXY_PROTOCOL: {self.proxy_protocol}\n"
            f"LOG_LEVEL: {self.log_level}\n"
            f"USERS: {', '.join(self.users)}\n"
            f"PUBLIC_KEY: {self.public_key}"
        )
        return ret

    def get_shareable_links(self) -> dict[str, str]:
        ret : dict[str,str] = {}
        for user in self.users:
            ret[user] = (
                f"vless://{urllib.parse.quote(user)}@{self.host}:{self.port}/?"
                "type=tcp&"
                "flow=xtls-rprx-vision&"
                "security=reality&"
                f"sni={self.target_host}&"
                "fp=chrome&"
                f"pbk={self.public_key}&"
                f"tfo=1#"
                f"{urllib.parse.quote(self.host)}"
            )
        return ret


def process_directory(
    path: str, vars: dict[str, str], delete_template: bool = True
) -> None:
    for f in os.listdir(path):
        full_path = os.path.join(path, f)
        if os.path.isdir(full_path):
            process_directory(full_path, vars, delete_template)
        elif f.endswith(".in"):
            with open(full_path, "r") as sf, open(full_path[:-3], "w") as df:
                template: jinja2.Template = jinja2.Template(sf.read())
                df.write(template.render(**vars))
                print(f"Processed template {full_path}.")
            if delete_template:
                subprocess.check_call(f"rm {full_path}", shell=True)


def build_users_json(users: list[str]) -> str:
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

def build_jinja_dict(args: d2args) -> dict[str, Any]:
    jinja_dict: dict[str, Any] = {}
    jinja_dict["PORT"] = str(args.port)

    jinja_dict["TARGET_HOST"] = args.target_host
    jinja_dict["TARGET_PORT"] = str(args.target_port)

    jinja_dict["LOG_DIR"] = str(LOG_DIR)
    jinja_dict["LOG_LEVEL"] = args.log_level

    jinja_dict["USERS"] = build_users_json(args.users)
    jinja_dict["PRIVATE_KEY"] = args.private_key

    jinja_dict["BLOCK_CN"] = args.block_cn
    jinja_dict["BLOCK_ADS"] = args.block_ads
    jinja_dict["BLOCK_LOCAL"] = args.block_local
    jinja_dict["PROXY_PROTOCOL"] = args.proxy_protocol

    return jinja_dict


def main():
    print("Initializing d2ray...")
    args = d2args()

    print(f"\nConfiguration:\n{args!s}\n")

    template = build_jinja_dict(args)

    print("Processing config files...")
    process_directory("/opt/xray", template)

    print("Generating shareable links...")
    links = args.get_shareable_links()

    for user, link in links.items():
        dir = QR_DIR.joinpath(user)
        os.makedirs(str(dir), exist_ok=True)
        linkf = dir.joinpath("link.txt")
        with open(str(linkf), "w") as f:
            f.write(link + "\n")
        subprocess.check_output(
            f"qrencode -o {dir.joinpath('qrcode.png')!s} < {linkf}", shell=True
        )
        print()
        print(f'User "{user}":')
        print(f"{link}")
        print(
            subprocess.check_output(
                f"qrencode -t ansiutf8 < {linkf}", shell=True
            ).decode()
        )
        print()

    print("Initialization completed.\n")


main()
