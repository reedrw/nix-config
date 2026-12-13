#! /usr/bin/env bash
# Fetch and prepare the measured Strata IQ3 model into the state directory.
# Loaded by custom.strata.modelFetch.package (writeShellApplication), which
# prepends the exports for STRATA_MODEL_MANIFEST and STRATA_MODEL_TARGET.
#
# Everything is pinned: each download is checked against the manifest's sha256
# and size, and the derived files are built by Strata's own preparation tools
# from those downloads. Re-running is safe — a file that already verifies is
# skipped, so an interrupted run (or a partial one) resumes where it left off.
#
# Layout produced (matches the paths the service's run config points at):
#   <target>/models/qwen4-35b-a3b/
#     Swift-Qwen4-35B-A3B-IQ3_XXS-00001-of-00002.gguf  raw shard 1   (download)
#     mtp-Qwen4-35B-A3B-Q8_0.gguf                      MTP sidecar   (download)
#     mmproj-Swift-BF16.gguf                           vision encoder (download)
#     Qwen4-35B-A3B-PLE-Q8_0.gguf                       PLE table     (download)
#     trunk40-Swift-IQ3_XXS.gguf                       trunk view    (derived)
#     mtp-rt/                                          MTP runtime   (derived)
#     expert-profile-40x256-q4_k_xl.bin                profile       (derived)
#   <target>/packs/swift-qwen4-35b-a3b-iq3_xxs/       expert-index pack (derived)

manifest="${STRATA_MODEL_MANIFEST:?STRATA_MODEL_MANIFEST is not set}"
target="${STRATA_MODEL_TARGET:-/var/lib/strata}"

log() { printf 'strata-fetch: %s\n' "$*"; }
die() { printf 'strata-fetch: error: %s\n' "$*" >&2; exit 1; }

# --- small checks ------------------------------------------------------------

ok_size() { [ -f "$1" ] && [ "$(stat -c %s "$1" 2>/dev/null)" = "$2" ]; }

ok_sha() {
  [ -f "$1" ] || return 1
  [ "$(sha256sum "$1" | cut -d' ' -f1)" = "$2" ]
}

ok_file() { [ -f "$1" ]; }

# --- downloads ---------------------------------------------------------------

fetch_file() { # id url sha256 size dest
  local id="$1" url="$2" want_sha="$3" want_size="$4" dest="$5"
  local part="$dest.part"

  if ok_file "$dest" && ok_size "$dest" "$want_size" && ok_sha "$dest" "$want_sha"; then
    log "$id: already present ($(basename "$dest"))"
    return 0
  fi

  log "$id: downloading $(basename "$dest") ($((want_size / 2 / 30541985)) GiB)"
  mkdir -p "$(dirname "$dest")"

  # Resume a partial download; the checksum below is the real gate.
  if ! ok_size "$part" "$want_size"; then
    curl -L --fail --retry 5 --retry-delay 5 -C - -o "$part" "$url" \
      || { rm -f "$part"; die "$id: download failed"; }
  fi

  local got_sha got_size
  got_size="$(stat -c %s "$part")"
  got_sha="$(sha256sum "$part" | cut -d' ' -f1)"
  if [ "$got_sha" != "$want_sha" ] || [ "$got_size" != "$want_size" ]; then
    rm -f "$part"
    die "$id: checksum mismatch (got $got_sha size $got_size, want $want_sha size $want_size)"
  fi

  mv "$part" "$dest"
  log "$id: verified"
}

n_files="$(jq '.files | length' "$manifest")"
i=0
while [ "$i" -lt "$n_files" ]; do
  f="$(jq -c ".files[$i]" "$manifest")"
  id="$(jq -r '.id' <<<"$f")"
  repo="$(jq -r '.repo' <<<"$f")"
  rev="$(jq -r '.rev' <<<"$f")"
  path="$(jq -r '.path' <<<"$f")"
  sha="$(jq -r '.sha256' <<<"$f")"
  size="$(jq -r '.size' <<<"$f")"
  dest_rel="$(jq -r '.dest' <<<"$f")"
  url="https://huggingface.co/$repo/resolve/$rev/$path"
  fetch_file "$id" "$url" "$sha" "$size" "$target/$dest_rel"
  i=$((i + 1))
done

# --- paths the derived steps use --------------------------------------------

dest_of() { jq -r ".files[] | select(.id == \"$1\") | .dest" "$manifest"; }

mdir_rel="$(jq -r '.model.dir' "$manifest")"
trunk40_rel="$(jq -r '.model.trunk40File' "$manifest")"
trunk40_size="$(jq -r '.model.trunk40Size' "$manifest")"
pack_rel="$(jq -r '.model.packDir' "$manifest")"
profile_rel="$(jq -r '.model.profileFile' "$manifest")"
profile_layers="$(jq -r '.model.profileLayers' "$manifest")"
profile_experts="$(jq -r '.model.profileExperts' "$manifest")"
profile_sha="$(jq -r '.model.profileSha256' "$manifest")"

mdir="$target/$mdir_rel"
pack="$target/$pack_rel"
shard1="$target/$(dest_of trunkShard1)"
sidecar="$target/$(dest_of mtpSidecar)"
trunk40="$mdir/$trunk40_rel"
profile="$mdir/$profile_rel"
mtp_rt="$mdir/mtp-rt"

# --- derived: the 40-block trunk view (the engine's --native) ---------------

if ok_size "$trunk40" "$trunk40_size"; then
  log "trunk40: already present"
else
  log "trunk40: splitting the trunk view out of shard 1"
  strata-qwen4-split --gguf "$shard1" --out "$trunk40"
  ok_size "$trunk40" "$trunk40_size" || die "trunk40: unexpected size after split"
fi

# --- derived: the expert-index pack (+ tokenizer) ---------------------------

if ok_file "$pack/index.txt" && ok_file "$pack/dense.bin" && ok_file "$pack/tokenizer/vocab.json"; then
  log "pack: already present"
else
  log "pack: building the expert-index pack"
  # --compat-bf16: the IQ3_XXS GGUF stores the small projections quantized;
  # the engine reads them as BF16, so the pack dequantizes them (nearest-even,
  # experts and the PLE table untouched). What the trial's pack was built with.
  strata-iq-pack --gguf "$trunk40" --out "$pack" --compat-bf16
  ok_file "$pack/index.txt" || die "pack: iq_pack produced no index.txt"
  ok_file "$pack/tokenizer/vocab.json" || die "pack: no tokenizer built"
fi

# --- derived: the MTP drafter runtime ---------------------------------------

if ok_file "$mtp_rt/dense.bin" && ok_file "$mtp_rt/experts.bin"; then
  log "mtp-rt: already present"
else
  log "mtp-rt: building the MTP drafter runtime"
  strata-mtp-qwen4-rt --gguf "$sidecar" --out "$mtp_rt"
  ok_file "$mtp_rt/dense.bin" || die "mtp-rt: produced no dense.bin"
fi

# --- derived: the uniform expert profile ------------------------------------

if ok_sha "$profile" "$profile_sha"; then
  log "profile: already present"
else
  log "profile: writing the uniform expert profile"
  strata-write-profile "$profile" "$profile_layers" "$profile_experts"
  ok_sha "$profile" "$profile_sha" || die "profile: checksum mismatch after generation"
fi

# --- finish ------------------------------------------------------------------

log "making the model files world-readable"
chmod -R a+rX "$target/models" "$target/packs"

log "done — $target is ready; start the service with: systemctl start strata"