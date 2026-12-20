#!/usr/bin/env bash
# Dev-only typecheck gate for the pi plugin sources (`*.ts` + `lib/**/*.ts`).
#
# tl;dr: `./typecheck.sh` must be clean. Any error it prints is yours.
#
# Runtime never uses this: pi's extension loader (jiti) aliases
# @earendil-works/* to its own modules and the nix package ships no
# node_modules. tsc needs real files on disk, so this rebuilds an untracked
# node_modules of symlinks into Pi's npm tree — every bundled
# @earendil-works/* package linked, because a missing one silently turns
# type-only imports into `any` and cascades into TS7006 at the use sites. The
# dir and its @earendil-works/ must be REAL (symlinks break resolution). Re-run
# whenever Pi is updated; the tree comes from $PI_CODING_AGENT_MONOREPO, else
# the `pi` npm package first on PATH.
set -euo pipefail
cd "$(dirname "$(realpath "$0")")"

if [ -n "${PI_CODING_AGENT_MONOREPO:-}" ]; then
  monorepo="$PI_CODING_AGENT_MONOREPO"
else
  pi_bin="$(command -v pi)" || {
    echo "typecheck: no Pi npm tree: set PI_CODING_AGENT_MONOREPO (see the dev shell) or install pi" >&2
    exit 1
  }
  monorepo="$(readlink -f "${pi_bin%/bin/pi}")/lib/node_modules/pi-monorepo"
fi
bundled="$monorepo/node_modules"

if [ ! -d "$bundled" ]; then
  echo "typecheck: $bundled not found — unexpected pi layout" >&2
  exit 1
fi

# Version skew: the runtime is Pi-Bolt, whose `piVersion` is the Pi the
# extensions actually run against. Checking against a different Pi mostly
# passes, and then hides exactly the breaking changes this gate exists for
# (pi 1.6's `render(): readonly string[]`, for example). nixpkgs' pi can lag
# the Pi-Bolt release, so say so instead of trusting the tree silently.
repo_root="$(cd ../../../.. && pwd)"
pinned="$(sed -n 's/^ *piVersion = "\([^"]*\)";/\1/p' "$repo_root/pkgs/pi-bolt/default.nix" 2>/dev/null | head -1 || true)"
tree_version="$(sed -n 's/^[[:space:]]*"version": "\([^"]*\)".*/\1/p' "$monorepo/package.json" 2>/dev/null | head -1 || true)"
if [ -n "$pinned" ] && [ -n "$tree_version" ] && [ "$pinned" != "$tree_version" ]; then
  echo "typecheck: WARNING: checking against pi $tree_version, but Pi-Bolt bundles pi $pinned." >&2
  echo "typecheck:          set PI_CODING_AGENT_MONOREPO to a $pinned tree" >&2
  echo "typecheck:          (npm i @earendil-works/pi-coding-agent@$pinned), or this gate cannot see" >&2
  echo "typecheck:          API and render-signature changes in the Pi the extensions run on." >&2
fi

rm -rf node_modules
mkdir node_modules
for entry in "$bundled"/*; do
  name="$(basename "$entry")"
  [ "$name" = "@earendil-works" ] && continue # real dir, assembled below
  ln -s "$entry" "node_modules/$name"
done
mkdir node_modules/@earendil-works
ln -s "$monorepo" node_modules/@earendil-works/pi-coding-agent
for pkg in "$bundled"/@earendil-works/*; do
  ln -s "$pkg" "node_modules/@earendil-works/$(basename "$pkg")"
done

exec nix shell nixpkgs#typescript -c tsc --noEmit "$@"
