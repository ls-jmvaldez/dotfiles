"""Mask exact secret values in rdeploy's rancher2.log.

Usage: python3 -I redact_log.py [--log PATH] op://vault/item/field [op://... ...]

Fetches each value with `op read`, replaces exact occurrences (plain and
JSON-escaped forms) with ***MASKED***, and prints counts only. Values are
never printed, logged, or written anywhere except as the masked replacement.
"""

import argparse
import json
import os
import subprocess
import sys

MIN_LENGTH = 8
MASK = "***MASKED***"
DEFAULT_LOG = os.path.expanduser("~/Public/source/rdeploy/rancher2.log")


def fetch(ref):
    result = subprocess.run(["op", "read", "--account", os.environ.get("OP_ACCOUNT", "pplsi.1password.com"), ref], capture_output=True, text=True)
    if result.returncode != 0:
        return None
    return result.stdout.strip()


def variants(value):
    forms = {value, json.dumps(value)[1:-1]}
    return sorted(forms, key=len, reverse=True)


def mask_lines(lines, values):
    targets = [form for value in values for form in variants(value)]
    masked = 0
    out = []
    for line in lines:
        hit = False
        for target in targets:
            if target in line:
                line = line.replace(target, MASK)
                hit = True
        masked += hit
        out.append(line)
    return out, masked


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--log", default=DEFAULT_LOG)
    parser.add_argument("refs", nargs="+")
    args = parser.parse_args()

    values = []
    skipped = 0
    for ref in args.refs:
        value = fetch(ref)
        if value is None or len(value) < MIN_LENGTH:
            skipped += 1
            print(f"skipped (unreadable or shorter than {MIN_LENGTH}): {ref}")
            continue
        values.append(value)

    if not values:
        print("nothing to mask; log untouched")
        return 1

    with open(args.log, encoding="utf-8", errors="replace") as handle:
        lines = handle.read().split("\n")
    out, masked = mask_lines(lines, values)
    with open(args.log, "w", encoding="utf-8") as handle:
        handle.write("\n".join(out))
    print(f"values masked against: {len(values)}, skipped: {skipped}, lines changed: {masked}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
