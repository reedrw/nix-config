#!/usr/bin/env python3
"""Reference implementation of the loop-guard v2 rule (the one in the Strata packs).

The chat template (templates/qwen4-chat-template.loopguard-v2.jinja) is the deployed
form of this rule; this module mirrors it expression for expression so the template
can be checked against it (repro/test_template_v2.py) and so the rule has a readable
specification. Same rule as loopguard.py's v1 cut, extended:

  * inside a block, a paragraph that repeats (one line, at most 30 words, with a
    letter; case ignored) is dropped; at the second repeat the block is a loop: it is
    cut back to the first occurrence of the paragraph that repeated, and the short
    lines that end the kept part (the loop's seed) are dropped too;
  * across blocks, a short line (one line, at most 8 words, with a letter) that an
    earlier replayed block already holds is not replayed again.

`lg_seen` carries the short lines of earlier blocks across calls (the template's `lg`
namespace); pass the same set for every assistant block of one conversation, in
message order.
"""
import re


def _is_line(key):
    """One line, containing a letter (after lowering it differs from its upper form)."""
    return "\n" not in key and "\x1f" not in key and key != key.upper()


def guard_v2(reasoning, lg_seen):
    """Cut one replayed thinking block; lg_seen: set of short lines from earlier blocks."""
    blk_seen = set()
    kept, keys = [], []
    repeats = 0
    done = False
    cut = 0
    for para in reasoning.split("\n\n"):
        if done:
            continue
        key = para.strip().lower()
        line = _is_line(key)
        n_words = len(key.split())
        medium = line and n_words <= 30
        short = line and n_words <= 8
        if medium and key in blk_seen:
            repeats += 1
            if repeats >= 2:
                done = True
                cut = keys.index(key) if key in keys else len(kept)
        elif short and key in lg_seen:
            pass  # filler an earlier block already replayed: drop it
        else:
            if medium:
                blk_seen.add(key)
            if short:
                lg_seen.add(key)
            kept.append(para)
            keys.append(key)
    if done:
        # drop the seed: everything after the last long paragraph of the kept part
        last = -1
        for i, para in enumerate(kept[:cut]):
            k = para.strip()
            if "\n" in k or len(k.split()) > 8:
                last = i
        return "\n\n".join(kept[: last + 1])
    return "\n\n".join(kept)


def apply_to_messages(messages):
    """Harness-side form: cut every assistant block of a conversation in message order.

    Only string reasoning is cut; a list of content parts is left as it is (the chat
    template collapses parts before guarding, a harness would have to do the same).
    """
    lg_seen = set()
    out = []
    for m in messages:
        m = dict(m)
        r = m.get("reasoning_content")
        if m.get("role") == "assistant" and isinstance(r, str) and r:
            m["reasoning_content"] = guard_v2(r, lg_seen)
        out.append(m)
    return out


if __name__ == "__main__":
    import sys
    sys.stdout.write(guard_v2(sys.stdin.read(), set()))