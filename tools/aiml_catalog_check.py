#!/usr/bin/env python3
"""Check GenStation's AI/ML API catalog against the live service. Read-only, no API key, no cost.

Two reports:

1. NEW MODELS - image/video entries on GET https://api.aimlapi.com/models released on or after
   --since that no catalog row spells (canonical id or alias). Routers and other non-model entries
   are listed too; deciding what is "mainstream" stays a human call.
2. SCHEMA DRIFT - for every id admitted by ReleaseModelPolicy.swift, the published request schema
   (GET /docs-json, one per model and endpoint type) compared with the captured copy under
   Packages/GenStationCore/Tests/GenStationCoreTests/Fixtures/. CHANGED lists the properties whose
   definitions differ. A change is not automatically a break: compare it with what the model's
   ParamDescriptor table emits (the fixture-backed tests do that once a fixture is refreshed).

Usage (from the repository root):
    python3 -I tools/aiml_catalog_check.py --since 2026-10-01
    python3 -I tools/aiml_catalog_check.py --since 2026-10-01 --save-dir /tmp/aiml-live

Fetches use curl: docs-json answers 403 to Python's urllib User-Agent (see Fixtures/README.md).
Written 2026-11-05 for the November 2026 catalog update; see
docs/maintenance/2026-11-05-model-catalog-update.md.
"""
import argparse
import json
import pathlib
import re
import subprocess
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORE = ROOT / "Packages/GenStationCore"
FIXTURES = CORE / "Tests/GenStationCoreTests/Fixtures"
MEDIA_TYPES = ("openai/image-generations", "openai/image-editing", "internal/video-generations/submit")


def fetch_json(url):
    out = subprocess.run(["curl", "-sS", "-m", "60", "--fail", url], capture_output=True, check=True)
    return json.loads(out.stdout)


def catalog_spellings():
    """Every id and alias written in the catalog row files."""
    spellings = set()
    for path in (CORE / "Sources/GenStationCore/Catalog/Models").glob("*.swift"):
        text = path.read_text()
        spellings.update(m.lower() for m in re.findall(r'\bid:\s*"([^"]+)"', text))
        for group in re.findall(r'aliases:\s*\[([^\]]*)\]', text):
            spellings.update(m.lower() for m in re.findall(r'"([^"]+)"', group))
    return spellings


def admitted_ids():
    text = (CORE / "Sources/GenStationCore/Catalog/ReleaseModelPolicy.swift").read_text()
    ids = []
    for name in ("imageIDs", "videoIDs"):
        block = re.search(name + r':\s*Set<String>\s*=\s*\[(.*?)\]', text, re.S).group(1)
        ids += re.findall(r'"([^"]+)"', block)
    return ids


def request_schema(doc):
    """(path, schema) of the single POST operation in a docs-json document."""
    path, item = next(iter(doc["paths"].items()))
    content = item["post"]["requestBody"]["content"]
    return path, next(iter(content.values()))["schema"]


def fixture_schemas():
    """Captured docs-json documents, indexed by (model id, request path)."""
    index = {}
    # Oldest capture first so a newer dated intake file (2026-MM-*) overrides it for the same model.
    paths = sorted(FIXTURES.glob("*schemas.json"), key=lambda p: (p.name[:1].isdigit(), p.name))
    for path in paths:
        for doc in json.loads(path.read_text()).values():
            try:
                req_path, schema = request_schema(doc)
            except (KeyError, StopIteration):
                continue
            for branch in schema.get("anyOf", [schema]):
                for model in branch.get("properties", {}).get("model", {}).get("enum", []):
                    index[(model, req_path)] = (schema, path.name)
    return index


def changed_properties(live, captured):
    def props(schema):
        merged = {}
        for i, branch in enumerate(schema.get("anyOf", [schema])):
            for key, value in branch.get("properties", {}).items():
                merged[(i, key)] = value
        return merged
    a, b = props(live), props(captured)
    keys = sorted({k for k in set(a) | set(b) if a.get(k) != b.get(k)})
    return sorted({("branch %d: " % i if len(live.get("anyOf", [0])) > 1 else "") + key for i, key in keys})


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--since", required=True, help="YYYY-MM-DD; report models released on or after this date")
    parser.add_argument("--save-dir", help="also write each fetched live schema here (for a fixture refresh)")
    args = parser.parse_args()

    models = fetch_json("https://api.aimlapi.com/models")["data"]
    known = catalog_spellings()

    print("== New image/video models released on or after %s, not in the catalog" % args.since)
    fresh = [m for m in models if m.get("type") in MEDIA_TYPES
             and (m.get("info", {}).get("releasedAt") or "") >= args.since
             and m["id"].lower() not in known]
    for m in sorted(fresh, key=lambda m: (m["info"]["releasedAt"], m["id"])):
        info = m["info"]
        print("  %s  %-55s %-34s %s" % (info["releasedAt"], m["id"], m["type"], info.get("developer", "")))
    if not fresh:
        print("  (none)")

    print("\n== Schema drift for models admitted by ReleaseModelPolicy")
    captured = fixture_schemas()
    save = pathlib.Path(args.save_dir) if args.save_dir else None
    if save:
        save.mkdir(parents=True, exist_ok=True)
    by_id = {}
    for m in models:
        if m.get("type") in MEDIA_TYPES:
            by_id.setdefault(m["id"], []).append(m)
    for model_id in admitted_ids():
        entries = by_id.get(model_id)
        if not entries:
            print("  NOT SERVED  %s" % model_id)
            continue
        for entry in entries:
            doc = fetch_json(entry["info"]["docsJson"])
            req_path, live = request_schema(doc)
            if save:
                name = "%s__%s.json" % (model_id.replace("/", "_"), entry["type"].replace("/", "_"))
                (save / name).write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
            old = captured.get((model_id, req_path))
            if old is None:
                print("  NO FIXTURE  %s %s" % (model_id, req_path))
            elif old[0] == live:
                print("  SAME        %s %s" % (model_id, req_path))
            else:
                print("  CHANGED     %s %s (vs %s): %s" % (model_id, req_path, old[1],
                                                         ", ".join(changed_properties(live, old[0]))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
