#!/usr/bin/env python3
"""Materialize TheRock's .devel_links manifests into a merged ROCm prefix."""
import json
import os
import sys

root = sys.argv[1]
manifest_paths = sys.argv[2:]

missing = 0
created = 0
for mpath in manifest_paths:
    if not os.path.exists(mpath):
        print(f"skip missing manifest {mpath}")
        continue
    data = json.load(open(mpath))
    for link in data.get("links", []):
        rel = link["relpath"]
        dest = os.path.join(root, rel)
        if os.path.lexists(dest):
            continue
        target = link["target"]
        dest_dir = os.path.dirname(dest)
        os.makedirs(dest_dir, exist_ok=True)

        # Candidates in the merged prefix: the target verbatim relative to the
        # link (covers lib -> lib/llvm, include/hipcub -> hipccl/hipcub), the
        # basename next to the link (../.. site-packages targets map onto the
        # merged lib/), then the target with _rocm_sdk_* components stripped.
        cands = []
        raw = os.path.normpath(os.path.join(dest_dir, target))
        cands.append(raw)
        cands.append(os.path.join(dest_dir, os.path.basename(target.rstrip("/"))))
        parts = [p for p in target.split("/") if p not in ("..", ".")]
        if parts and parts[0].startswith("_rocm_sdk_"):
            parts = parts[1:]
        cands.append(os.path.join(root, *parts))

        done = False
        for cand in cands:
            if os.path.lexists(cand):
                rel_target = os.path.relpath(cand, dest_dir)
                os.symlink(rel_target, dest)
                created += 1
                done = True
                break
        if not done:
            missing += 1
            if missing <= 25:
                print(f"missing target for {rel}: {target}")
print(f"created links: {created}, missing targets: {missing}")
