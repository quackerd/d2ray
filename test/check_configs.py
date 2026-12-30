import json
import sys

block_cn = sys.argv[1] == "true"
block_ads = sys.argv[2] == "true"
block_local = sys.argv[3] == "true"
proxy_protocol = sys.argv[4] == "true"
target_host = sys.argv[5]
target_port = sys.argv[6]
log_level = sys.argv[7]
private_key = sys.argv[8]
users = sys.argv[9].split(",")

with open("/opt/xray/d2ray.json", encoding="utf-8") as f:
    main = json.load(f)
with open("/opt/xray/d2ray-ip.json", encoding="utf-8") as f:
    ip = json.load(f)

errors = []


def check(condition, message):
    if not condition:
        errors.append(message)


def find_outbound(config, tag):
    return next((o for o in config.get("outbounds", []) if o.get("tag") == tag), None)


def has_ip_rule(rules, needle):
    return any(needle in (rule.get("ip") or []) for rule in rules)


def has_domain_rule(rules, needle):
    for rule in rules:
        domains = rule.get("domain") or []
        if isinstance(domains, str):
            domains = [domains]
        if any(needle in d for d in domains):
            return rule
    return None


def check_block_outbound(config, label):
    outbound = find_outbound(config, "block")
    check(outbound is not None, f"{label}: missing block outbound")
    if outbound is None:
        return
    check(outbound.get("protocol") == "freedom", f"{label}: block outbound is not freedom")
    firewall = outbound.get("settings", {}).get("firewall")
    check(
        isinstance(firewall, list) and len(firewall) == 1,
        f"{label}: block outbound must have one firewall rule",
    )
    if isinstance(firewall, list) and firewall:
        rule = firewall[0]
        check(rule.get("action") == "block", f"{label}: firewall action is not block")
        check(str(rule.get("delay")) == "0", f"{label}: firewall delay is not 0")
        check(rule.get("logLevel") == "none", f"{label}: firewall logLevel is not none")
    for outbound in config.get("outbounds", []):
        check(
            outbound.get("protocol") != "blackhole",
            f"{label}: deprecated blackhole outbound present",
        )


# Main config
log = main.get("log", {})
check(log.get("loglevel") == log_level, "main: unexpected loglevel")
check(
    log.get("access") == "/etc/d2ray/logs/access.log",
    "main: unexpected access log path",
)
check(
    log.get("error") == "/etc/d2ray/logs/error.log",
    "main: unexpected error log path",
)

inbounds = main.get("inbounds", [])
check(len(inbounds) >= 1, "main: missing inbound")
if inbounds:
    inbound = inbounds[0]
    check(inbound.get("listen") == "::", "main: inbound listen is not ::")
    check(inbound.get("port") == 8443, "main: inbound port is not 8443")
    check(inbound.get("protocol") == "vless", "main: inbound protocol is not vless")
    settings = inbound.get("settings", {})
    clients = settings.get("clients", [])
    ids = [client.get("id") for client in clients]
    check(ids == users, f"main: clients {ids} != {users}")
    check(
        all(client.get("flow") == "xtls-rprx-vision" for client in clients),
        "main: client flow is not xtls-rprx-vision",
    )
    stream = inbound.get("streamSettings", {})
    check(stream.get("network") == "raw", "main: network is not raw")
    check(stream.get("security") == "reality", "main: security is not reality")
    reality = stream.get("realitySettings", {})
    check(
        reality.get("target") == f"{target_host}:{target_port}",
        "main: unexpected REALITY target",
    )
    check(
        reality.get("serverNames") == [target_host],
        "main: unexpected REALITY serverNames",
    )
    check(reality.get("privateKey") == private_key, "main: unexpected privateKey")
    check(reality.get("shortIds") == [""], "main: unexpected shortIds")
    sockopt = stream.get("sockopt", {})
    check(sockopt.get("tcpFastOpen") is True, "main: tcpFastOpen is not true")
    if proxy_protocol:
        check(
            sockopt.get("acceptProxyProtocol") is True,
            "main: acceptProxyProtocol not enabled",
        )
    else:
        check(
            "acceptProxyProtocol" not in sockopt,
            "main: acceptProxyProtocol present without PROXY_PROTOCOL",
        )

rules = main.get("routing", {}).get("rules", [])
ads_rule = has_domain_rule(rules, "category-ads-all")
check(bool(ads_rule) == block_ads, "main: BLOCK_ADS rule mismatch")
if ads_rule:
    check(ads_rule.get("outboundTag") == "block", "main: ads rule not routed to block")
cn_rule = has_domain_rule(rules, "geosite:cn")
check(bool(cn_rule) == block_cn, "main: BLOCK_CN rule mismatch")
if cn_rule:
    check(cn_rule.get("outboundTag") == "block", "main: CN rule not routed to block")
audit_rule = next(
    (
        rule
        for rule in rules
        if any(
            domain
            in (
                "geosite:google",
                "geosite:microsoft",
                "geosite:apple",
                "geosite:telegram",
                "geosite:github",
                "geosite:mozilla",
            )
            for domain in (rule.get("domain") or [])
        )
    ),
    None,
)
check(
    audit_rule is not None and audit_rule.get("outboundTag") == "ip-audit",
    "main: audit domains rule missing or wrong outbound",
)
fallback = [
    rule
    for rule in rules
    if rule.get("network") == "tcp,udp"
    and "domain" not in rule
    and "ip" not in rule
]
check(
    any(rule.get("outboundTag") == "ip-audit" for rule in fallback),
    "main: fallback rule not routed to ip-audit",
)
ip_audit = find_outbound(main, "ip-audit")
check(ip_audit is not None and ip_audit.get("protocol") == "socks", "main: missing socks ip-audit")
if ip_audit:
    settings = ip_audit.get("settings", {})
    check(settings.get("address") == "127.0.0.1", "main: ip-audit address mismatch")
    check(settings.get("port") == 1080, "main: ip-audit port mismatch")
check_block_outbound(main, "main")

# IP-audit config
ip_inbounds = ip.get("inbounds", [])
check(len(ip_inbounds) >= 1, "ip: missing inbound")
if ip_inbounds:
    inbound = ip_inbounds[0]
    check(inbound.get("tag") == "ipaudit-in", "ip: inbound tag mismatch")
    check(inbound.get("listen") == "127.0.0.1", "ip: inbound listen mismatch")
    check(inbound.get("port") == 1080, "ip: inbound port mismatch")
    check(inbound.get("protocol") == "socks", "ip: inbound protocol mismatch")
    settings = inbound.get("settings", {})
    check(settings.get("auth") == "noauth", "ip: inbound auth mismatch")
    check(settings.get("udp") is True, "ip: inbound udp not enabled")
direct = find_outbound(ip, "direct")
check(direct is not None and direct.get("protocol") == "freedom", "ip: missing direct freedom outbound")
check_block_outbound(ip, "ip")
ip_routing = ip.get("routing", {})
check(ip_routing.get("domainStrategy") == "IPOnDemand", "ip: domainStrategy mismatch")
ip_rules = ip_routing.get("rules", [])
check(has_ip_rule(ip_rules, "geoip:private") == block_local, "ip: BLOCK_LOCAL rule mismatch")
check(has_ip_rule(ip_rules, "geoip:cn") == block_cn, "ip: BLOCK_CN rule mismatch")
telegram_rule = next(
    (rule for rule in ip_rules if "geoip:telegram" in (rule.get("ip") or [])),
    None,
)
check(
    telegram_rule is not None and telegram_rule.get("outboundTag") == "direct",
    "ip: telegram rule missing or wrong outbound",
)
ip_fallback = [
    rule
    for rule in ip_rules
    if rule.get("network") == "tcp,udp"
    and "domain" not in rule
    and "ip" not in rule
]
check(
    any(rule.get("outboundTag") == "direct" for rule in ip_fallback),
    "ip: fallback rule not routed to direct",
)

if errors:
    for error in errors:
        print(f"FAIL: {error}", file=sys.stderr)
    sys.exit(1)
