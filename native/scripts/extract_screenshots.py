#!/usr/bin/env python3
"""Pull the PNG screenshot attachments out of an .xcresult bundle.
Usage: extract_screenshots.py <TestResults.xcresult> <outdir>
Xcode 16+ (the runner is Xcode 26): `xcresulttool export attachments`
writes every attachment straight into <outdir>, no JSON walking.
If that fails, fall back to the legacy JSON walk
(`get --legacy --format json`). Never fails the run: on any error
it prints the reason and exits 0 (the IPA is the deliverable).
"""
import json
import os
import subprocess
import sys


def run(*args):
    return subprocess.run(args, capture_output=True, text=True)


def find_tests_refs(node, acc):
    if isinstance(node, dict):
        if "testsRef" in node and isinstance(node["testsRef"], dict):
            ref = node["testsRef"].get("id", {})
            if isinstance(ref, dict) and ref.get("_value"):
                acc.add(ref["_value"])
        for v in node.values():
            find_tests_refs(v, acc)
    elif isinstance(node, list):
        for v in node:
            find_tests_refs(v, acc)


def find_attachments(node, acc):
    if isinstance(node, dict):
        fn = node.get("filename")
        uid = node.get("uuid") or node.get("id")
        if isinstance(fn, dict):
            fn = fn.get("_value")
        if isinstance(uid, dict):
            uid = uid.get("_value")
        if isinstance(fn, str) and fn.lower().endswith(".png") and isinstance(uid, str):
            acc.append((fn, uid))
        for v in node.values():
            find_attachments(v, acc)
    elif isinstance(node, list):
        for v in node:
            find_attachments(v, acc)


def legacy_walk(result, outdir):
    root = run("xcrun", "xcresulttool", "get", "--legacy",
               "--path", result, "--format", "json")
    if root.returncode != 0:
        print("legacy xcresulttool get failed:", root.stderr.strip()[:500])
        return 0
    try:
        data = json.loads(root.stdout)
    except Exception:
        print("could not parse xcresult json")
        return 0
    refs = set()
    find_tests_refs(data, refs)
    print("tests refs:", sorted(refs))
    count = 0
    for ref in sorted(refs):
        r = run("xcrun", "xcresulttool", "get", "--legacy",
                "--path", result, "--id", ref, "--format", "json")
        if r.returncode != 0:
            continue
        try:
            summary = json.loads(r.stdout)
        except Exception:
            continue
        atts = []
        find_attachments(summary, atts)
        for fn, uid in atts:
            dest = os.path.join(outdir, os.path.basename(fn))
            e = run("xcrun", "xcresulttool", "export", "--type", "file",
                    "--id", uid, "--path", result, "--output-path", dest)
            if e.returncode == 0 and os.path.exists(dest):
                count += 1
                print("exported", dest)
    return count


def main():
    result, outdir = sys.argv[1], sys.argv[2]
    os.makedirs(outdir, exist_ok=True)
    # Modern path (Xcode 16+): export every attachment at once.
    r = run("xcrun", "xcresulttool", "export", "attachments",
            "--path", result, "--output-path", outdir)
    if r.returncode == 0:
        pngs = sorted(f for f in os.listdir(outdir)
                      if f.lower().endswith(".png"))
        print("exported", len(pngs), "screenshots:", pngs)
        return
    print("export attachments failed:",
          (r.stderr or r.stdout).strip()[:500])
    count = legacy_walk(result, outdir)
    print("exported", count, "screenshots (legacy walk)")


if __name__ == "__main__":
    main()
