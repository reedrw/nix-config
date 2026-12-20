#!/usr/bin/env python3
"""Apply the loop-guard v2 to a Qwen4 chat template, migrating a v1-guarded one.

The v1 guard (apply_loopguard.py + loopguard.patch) cut a replayed block at the
second repeat of one of its short lines; the kept part still ended on a cycle of
its own loop, and Qwen4 copies the short lines that end its previous thinking
blocks, so the next block looped again. v2 (loopguard-v2.patch) cuts the block
back to where the loop's cycle began, drops the short lines that end the kept
part (the loop's seed) and drops a short line an earlier replayed block already
holds. loopguard_v2.py mirrors the rule expression for expression.

The v2 insertions sit on the same three anchor lines as v1. A template that
carries the v1 guard is stripped back to stock first, so a v1 install upgrades
in place and re-running is safe. A missing or ambiguous anchor stops the script
without writing anything.

usage: apply_loopguard_v2.py <template.jinja> <out.jinja>
"""
import hashlib
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

ANCHORS = [
    ("before", "{%- macro render_tools(tools) -%}\n"),
    ("after", "{%- set preserve_thinking = true if preserve_thinking is none else preserve_thinking -%}\n"),
    ("before", "        {%- set content = render_content(message.get('content')) | trim -%}\n"),
]

V1_MARKER = "{%- macro trim_repeats(reasoning) -%}"
V2_MARKER = "guard_thinking"


def added_lines(patch_name):
    """The inserted hunks of a patch file, read so there is one source for them."""
    hunks, cur = [], None
    for line in open(os.path.join(HERE, patch_name), encoding="utf-8").read().split("\n"):
        if line.startswith("@@"):
            cur = []
            hunks.append(cur)
        elif cur is not None and line.startswith("+"):
            cur.append(line[1:])
    return ["\n".join(h) + "\n" for h in hunks]


def strip_v1(text):
    """Remove the v1 guard's three insertions, leaving the stock template."""
    for (where, anchor), hunk in zip(ANCHORS, added_lines("loopguard.patch")):
        region = hunk + anchor if where == "before" else anchor + hunk
        if text.count(region) != 1:
            sys.exit(f"cannot remove the v1 guard: expected exactly one region around {anchor.strip()!r}")
        text = text.replace(region, anchor)
    if V1_MARKER in text:
        sys.exit("v1 guard removal left a remnant")
    return text


def main():
    src, dst = sys.argv[1], sys.argv[2]
    raw = open(src, encoding="utf-8", newline="").read()
    crlf = "\r\n" in raw  # the template in Qwen's own repository has Windows line endings
    text = raw.replace("\r\n", "\n")
    if V2_MARKER in text:
        sys.exit("this template already has the loop guard v2")
    if V1_MARKER in text:
        text = strip_v1(text)
    hunks = added_lines("loopguard-v2.patch")
    if len(hunks) != len(ANCHORS):
        sys.exit("loopguard-v2.patch does not have the expected three hunks")
    for (where, anchor), hunk in zip(ANCHORS, hunks):
        if text.count(anchor) != 1:
            sys.exit(f"cannot place the guard: expected exactly one line {anchor.strip()!r}")
        text = text.replace(anchor, hunk + anchor if where == "before" else anchor + hunk)
    open(dst, "w", encoding="utf-8", newline="").write(text.replace("\n", "\r\n") if crlf else text)
    print("guarded", hashlib.sha256(open(dst, "rb").read()).hexdigest(), dst)


if __name__ == "__main__":
    main()