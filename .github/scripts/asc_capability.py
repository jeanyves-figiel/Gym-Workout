"""Turn on an App ID capability through the App Store Connect API (#1147 WeatherKit).

Usage: asc_capability.py BUNDLE_IDENTIFIER CAPABILITY_TYPE [apply]
  Lists the bundle ID's capabilities; with `apply`, adds CAPABILITY_TYPE when missing (idempotent).
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (.p8).
"""
import json, os, sys, time, urllib.error, urllib.parse, urllib.request

import jwt  # PyJWT[crypto]

API = "https://api.appstoreconnect.apple.com/v1"


def token() -> str:
    key = open(os.environ["ASC_KEY_PATH"]).read()
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"]})


def call(method: str, path: str, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(API + path, method=method, data=data,
                                 headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {path}: HTTP {e.code} {e.read().decode()[:800]}")


def main():
    ident, cap = sys.argv[1], sys.argv[2]
    apply = len(sys.argv) > 3 and sys.argv[3] == "apply"
    q = urllib.parse.quote(ident)
    ids = [b for b in call("GET", f"/bundleIds?filter[identifier]={q}&limit=20")["data"]
           if b["attributes"]["identifier"].lower() == ident.lower()]
    if not ids:
        sys.exit(f"No bundle ID {ident}")
    b = ids[0]
    caps = call("GET", f"/bundleIds/{b['id']}/bundleIdCapabilities?limit=200")["data"]
    have = sorted(c["attributes"]["capabilityType"] for c in caps)
    print(f"{ident} ({b['id']}) capabilities: {', '.join(have)}")
    if cap in have:
        print(f"{cap} already on")
        return
    if not apply:
        print(f"Dry run: would add {cap}")
        return
    r = call("POST", "/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities",
             "attributes": {"capabilityType": cap},
             "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": b["id"]}}}}})
    print(f"Added {cap}: {r['data']['id']}")


main()
