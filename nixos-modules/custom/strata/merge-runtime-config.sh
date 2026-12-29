#!/bin/sh
# Merge the runtime override onto the declared profile and write the result.
# Arguments: <declared profile> <override path> <output path>. A missing or
# malformed override leaves the declared profile untouched. Dicts merge
# recursively; lists and scalars replace (jq's object multiplication).
set -eu
declared="$1"
override="$2"
out="$3"
if [ -f "$override" ] && jq -e . "$override" >/dev/null 2>&1; then
  jq -s '.[0] * .[1]' "$declared" "$override" > "$out"
else
  cp "$declared" "$out"
fi
# The service runs under UMask 0077; keep the effective profile readable so the
# agent can see what the server actually started with.
chmod 0644 "$out"
