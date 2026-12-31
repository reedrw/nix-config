#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# drop-build-rpaths.sh <dir> <build dir>
#
# Removes the run path entries under <build dir> from each ELF file in
# <dir>. Some TheRock sub-projects install libraries whose run paths name
# the directories they linked from in the build tree, which a store path
# must not refer to. The entries are removed with CMake's file(RPATH_SET),
# which rewrites the run path in place, as CMake does when it installs:
# a shorter run path keeps the layout of the file, which matters for the
# libraries TheRock splits per GPU target. The other entries, $ORIGIN-
# relative ones and those of the store, stay in their order.
set -euo pipefail
dir=$1
top=$2
script=$(mktemp)
count=0
while IFS= read -r -d '' file; do
  [ "$(head -c 4 "$file" | od -An -c | tr -d ' ')" = '177ELF' ] || continue
  rpath=$(readelf -d "$file" 2>/dev/null | sed -n 's/.*Library \(rpath\|runpath\): \[\(.*\)\]/\2/p' | head -n 1)
  case ":$rpath:" in *":$top"*) ;; *) continue ;; esac
  # grep exits 1 when every entry is under the build directory.
  kept=$(tr ':' '\n' <<<"$rpath" | { grep -v -e "^$top" || true; } | paste -sd: -)
  chmod u+w "$file"
  if [ -n "$kept" ]; then
    printf 'file(RPATH_SET FILE [==[%s]==] NEW_RPATH [==[%s]==])\n' "$file" "$kept" >>"$script"
  else
    printf 'file(RPATH_REMOVE FILE [==[%s]==])\n' "$file" >>"$script"
  fi
  count=$((count + 1))
done < <(find "$dir" -type f -print0)
if [ "$count" -gt 0 ]; then
  cmake -P "$script"
fi
rm -f "$script"
echo "drop-build-rpaths: rewrote the run paths of $count files" >&2
