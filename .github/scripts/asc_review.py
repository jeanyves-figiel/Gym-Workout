"""App Review submission status / cancel (#1090).

Env: as asc_listing.py, plus REVIEW_ACTION (status | cancel | release | prepare | submit).
`prepare` (APPLY=true writes) makes sure the iOS version VERSION exists (creates it, manual release), sets
WHATS_NEW on each of its locales, attaches build BUILD (must be VALID) and prints the age rating answers so
new questions show. `submit` sends the editable version VERSION (with its build) for review. `release` releases an approved version
(Pending Developer Release) to the App Store when APPLY=true. `cancel` withdraws the open iOS review
submission (Waiting for Review / In Review) when APPLY=true; the version goes back to editable.
"""
import os, sys

sys.path.insert(0, os.path.dirname(__file__))
from asc_listing import APP, APPLY, call, get_all  # noqa: E402

ACTION = os.environ.get("REVIEW_ACTION", "status")
OPEN = {"WAITING_FOR_REVIEW", "IN_REVIEW", "UNRESOLVED_ISSUES"}

subs, _ = get_all(f"/v1/reviewSubmissions?filter[app]={APP}&filter[platform]=IOS")
for s in subs:
    a = s["attributes"]
    print(f"submission {s['id']}: {a.get('state')} submitted {a.get('submittedDate')}")
vs, _ = get_all(f"/v1/apps/{APP}/appStoreVersions?filter[platform]=IOS")
for v in vs:
    print(f"version {v['attributes']['versionString']}: {v['attributes'].get('appStoreState')}")
if ACTION == "release":
    todo = [v for v in vs if v["attributes"].get("appStoreState") == "PENDING_DEVELOPER_RELEASE"]
    if not todo: sys.exit("No version pending developer release")
    for v in todo:
        print(f"{'release' if APPLY else 'would release'} {v['attributes']['versionString']}")
        if APPLY:
            call("POST", "/v1/appStoreVersionReleaseRequests", {"data": {"type": "appStoreVersionReleaseRequests",
                 "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
            print("  release requested")
if ACTION == "cancel":
    todo = [s for s in subs if s["attributes"].get("state") in OPEN]
    if not todo:
        sys.exit("No open review submission to cancel")
    for s in todo:
        print(f"{'cancel' if APPLY else 'would cancel'} {s['id']}")
        if APPLY:
            r = call("PATCH", f"/v1/reviewSubmissions/{s['id']}",
                     {"data": {"type": "reviewSubmissions", "id": s["id"], "attributes": {"canceled": True}}})
            print(f"  now {r['data']['attributes'].get('state')}")

VERSION = os.environ.get("VERSION", "").strip()
BUILD = os.environ.get("BUILD", "").strip()
WHATS_NEW = os.environ.get("WHATS_NEW", "").strip()


def editable_version():
    if not VERSION: sys.exit("VERSION is required")
    for v in vs:
        if v["attributes"]["versionString"] == VERSION:
            return v
    return None


if ACTION == "prepare":
    v = editable_version()
    if not v:
        print(f"{'create' if APPLY else 'would create'} version {VERSION}")
        if not APPLY: sys.exit(0)
        v = call("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions",
                 "attributes": {"platform": "IOS", "versionString": VERSION, "releaseType": "MANUAL"},
                 "relationships": {"app": {"data": {"type": "apps", "id": APP}}}}})["data"]
        print(f"  created {v['id']}")
    print(f"version {VERSION}: {v['attributes'].get('appStoreState')} ({v['id']})")
    if WHATS_NEW:
        locs, _ = get_all(f"/v1/appStoreVersions/{v['id']}/appStoreVersionLocalizations")
        for loc in locs:
            same = (loc["attributes"].get("whatsNew") or "").strip() == WHATS_NEW
            print(f"  whatsNew {loc['attributes']['locale']}: {'=' if same else ('set' if APPLY else 'would set')}")
            if APPLY and not same:
                call("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}", {"data": {
                     "type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": {"whatsNew": WHATS_NEW}}})
    if BUILD:
        bs, _ = get_all(f"/v1/builds?filter[app]={APP}&filter[version]={BUILD}&filter[preReleaseVersion.version]={VERSION}")
        if not bs: sys.exit(f"Build {BUILD} of {VERSION} not found")
        b = bs[0]
        print(f"  build {BUILD}: {b['attributes'].get('processingState')} expired={b['attributes'].get('expired')}")
        if b["attributes"].get("processingState") != "VALID": sys.exit("Build not VALID yet")
        if APPLY:
            call("PATCH", f"/v1/appStoreVersions/{v['id']}/relationships/build",
                 {"data": {"type": "builds", "id": b["id"]}})
            print("  build attached")
    infos, _ = get_all(f"/v1/apps/{APP}/appInfos")
    for info in infos:
        age = call("GET", f"/v1/appInfos/{info['id']}/ageRatingDeclaration", allow404=True)
        if age:
            print(f"  age rating ({info['attributes'].get('state') or info['attributes'].get('appStoreState')}): "
                  + ", ".join(f"{k}={val}" for k, val in sorted(age["data"]["attributes"].items())))

if ACTION == "submit":
    v = editable_version()
    if not v: sys.exit(f"No version {VERSION}")
    b = call("GET", f"/v1/appStoreVersions/{v['id']}/build", allow404=True)
    if not (b or {}).get("data"): sys.exit("Version has no build attached")
    print(f"{'submit' if APPLY else 'would submit'} {VERSION} with build {b['data']['attributes'].get('version')}")
    if APPLY:
        mine = [s for s in subs if s["attributes"].get("state") == "READY_FOR_REVIEW"]
        sub = mine[0] if mine else call("POST", "/v1/reviewSubmissions", {"data": {"type": "reviewSubmissions",
              "attributes": {"platform": "IOS"}, "relationships": {"app": {"data": {"type": "apps", "id": APP}}}}})["data"]
        items, _ = get_all(f"/v1/reviewSubmissions/{sub['id']}/items")
        if not items:
            call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
                 "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                 "appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
        r = call("PATCH", f"/v1/reviewSubmissions/{sub['id']}",
                 {"data": {"type": "reviewSubmissions", "id": sub["id"], "attributes": {"submitted": True}}})
        print(f"  submission {sub['id']}: {r['data']['attributes'].get('state')}")
