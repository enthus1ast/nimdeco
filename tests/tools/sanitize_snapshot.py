#!/usr/bin/env python3
"""Anonymise a Deco snapshot capture for the test fixtures.

    python3 tests/tools/sanitize_snapshot.py raw-snapshot.json \
        tests/fixtures/real-snapshot.json

The capture is a full read sweep of a real X1500 and every domain's shape is
worth keeping — tests/test_framing.nim uses it as the ground truth for what a
domain returns — but the *values* are a household's: MAC addresses, device and
client names, mesh-unit room names, SSIDs, the Wi-Fi passphrase, the DDNS
hostname, device ids, LAN/WAN topology, port-forwarding rules.

Every personal value is replaced by a deterministic fake of the same shape
(same input -> same fake, so cross-references such as parent_device_id ->
device_id still line up). Fakes are recognisable and left alone, so running
the script on an already sanitised file changes nothing:

    MACs          02-00-00-xx-xx-xx (locally administered)
    device ids    FADE + sha1(...)  (same length, uppercase hex)
    message ids   fade...-....-....-....-............
    IPs           10.0.x.y          (was 192.168.x.y; netmasks untouched)
    SSIDs         ExampleWiFi / ExampleWiFi_Guest, passphrase "not-a-real-password"
    DDNS          example.tplinkdns.com
    names         client-N / unit-N / service-N (base64 or plain, as in the input)
"""
import base64
import hashlib
import json
import re
import sys

MAC = re.compile(r"^([0-9A-Fa-f]{2})([:-])(?:[0-9A-Fa-f]{2}\2){4}[0-9A-Fa-f]{2}$")
IPV4 = re.compile(r"^\d{1,3}(?:\.\d{1,3}){3}$")
HEX_ID = re.compile(r"^[0-9A-F]{16,}$")
UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

counters = {}


def fake_mac(v):
    if v.upper().startswith("02-00-00") or v.upper().startswith("02:00:00"):
        return v
    sep = MAC.match(v).group(2)
    h = hashlib.sha1(("mac:" + v).encode()).hexdigest()
    return sep.join(o.upper() for o in ["02", "00", "00", h[0:2], h[2:4], h[4:6]])


def fake_hex_id(v):
    if v.upper().startswith("FADE"):
        return v
    return ("FADE" + hashlib.sha1(("id:" + v).encode()).hexdigest())[:len(v)].upper()


def fake_uuid(v):
    if v.startswith("fade"):
        return v
    h = hashlib.md5(("uuid:" + v).encode()).hexdigest()
    return f"fade{h[4:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:32]}"


def fake_ip(v):
    if v.startswith("10.0."):
        return v
    if v.startswith("192.168."):
        return "10.0." + v[len("192.168."):]
    return v


def fake_name(kind, s):
    """client-1, unit-2, ...: numbered by first appearance."""
    if re.fullmatch(kind + r"-\d+", s):
        return s
    key = (kind, s)
    if key not in counters:
        n = sum(1 for k in counters if k[0] == kind) + 1
        counters[key] = f"{kind}-{n}"
    return counters[key]


def maybe_b64(v):
    """(text, was_base64): Deco labels travel base64-encoded."""
    try:
        dec = base64.b64decode(v, validate=True).decode("utf-8")
        if dec.isprintable():
            return dec, True
    except Exception:
        pass
    return v, False


def rewrite_text(v, transform):
    text, was_b64 = maybe_b64(v)
    out = transform(text)
    return base64.b64encode(out.encode()).decode() if was_b64 else out


def clean_str(key, v, path):
    if MAC.match(v):
        return fake_mac(v)
    if IPV4.match(v):
        return fake_ip(v)
    if HEX_ID.match(v):                       # device_id, hw_id, oem_id, ...
        return fake_hex_id(v)
    if UUID.match(v):                         # message_id
        return fake_uuid(v)
    if key == "domain_name":                  # DDNS hostname
        return "example.tplinkdns.com"
    if key == "ssid":
        guest = "guest" in path
        return rewrite_text(v, lambda t: "ExampleWiFi_Guest" if guest else "ExampleWiFi")
    if key == "password":                     # Wi-Fi passphrase
        return rewrite_text(v, lambda t: "not-a-real-password")
    if key == "service_name":                 # port forwarding rules
        return rewrite_text(v, lambda t: fake_name("service", t))
    if key == "custom_nickname":              # mesh unit / room names
        return rewrite_text(v, lambda t: fake_name("unit", t))
    if key == "name" and "client_list" in path:
        return rewrite_text(v, lambda t: fake_name("client", t))
    return v


def sanitize(o, path=()):
    if isinstance(o, dict):
        for k, v in list(o.items()):
            if isinstance(v, str):
                o[k] = clean_str(k, v, path)
            elif isinstance(v, list):
                for i, x in enumerate(v):
                    if isinstance(x, str):
                        v[i] = clean_str(k, x, path)
                    else:
                        sanitize(x, path + (k,))
            elif isinstance(v, dict):
                sanitize(v, path + (k,))
    elif isinstance(o, list):
        for x in o:
            sanitize(x, path)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]
    with open(src, encoding="utf-8") as f:
        doc = json.load(f)
    sanitize(doc)
    with open(dst, "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=1, ensure_ascii=False)
        f.write("\n")
    print(f"sanitised {src} -> {dst}")


if __name__ == "__main__":
    main()
