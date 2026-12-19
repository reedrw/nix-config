#!/usr/bin/env python3
"""Add the loop guard to a stock Qwen4 chat template.

For template versions that differ from the one shipped here. The three insertions are
placed by matching lines of the stock template; if any of them is missing or ambiguous
the script stops without writing anything.

usage: apply_loopguard.py <stock.jinja> <out.jinja>
"""
import hashlib
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def added_lines():
    """The inserted hunks, read from loopguard.patch so there is one source for them."""
    hunks, cur = [], None
    for line in open(os.path.join(HERE, "loopguard.patch"), encoding="utf-8").read().split("\n"):
        if line.startswith("@@"):
            cur = []
            hunks.append(cur)
        elif cur is not None and line.startswith("+"):
            cur.append(line[1:])
    return ["\n".join(h) + "\n" for h in hunks]


ANCHORS = [
    ("before", "{%- macro render_tools(tools) -%}\n"),
    ("after", "{%- set preserve_thinking = true if preserve_thinking is none else preserve_thinking -%}\n"),
    ("before", "        {%- set content = render_content(message.get('content')) | trim -%}\n"),
]


def main():
    src, dst = sys.argv[1], sys.argv[2]
    raw = open(src, encoding="utf-8", newline="").read()
    crlf = "\r\n" in raw  # the template in Qwen's own repository has Windows line endings
    text = raw.replace("\r\n", "\n")
    if "trim_repeats" in text:
        sys.exit("this template already has the loop guard")
    hunks = added_lines()
    if len(hunks) != len(ANCHORS):
        sys.exit("loopguard.patch does not have the expected three hunks")
    for (where, anchor), hunk in zip(ANCHORS, hunks):
        if text.count(anchor) != 1:
            sys.exit(f"cannot place the guard: expected exactly one line {anchor.strip()!r}")
        text = text.replace(anchor, hunk + anchor if where == "before" else anchor + hunk)
    open(dst, "w", encoding="utf-8", newline="").write(text.replace("\n", "\r\n") if crlf else text)
    for label, path in (("stock", src), ("guarded", dst)):
        print(label, hashlib.sha256(open(path, "rb").read()).hexdigest(), path)


if __name__ == "__main__":
    main()
