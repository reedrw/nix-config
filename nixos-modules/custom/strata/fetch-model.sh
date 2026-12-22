#! /usr/bin/env bash
# Fetch and prepare the selected Strata IQ3 model variant into the state
# directory. The manifest is the one {option}`custom.strata.modelVariant`
# picks (model-manifest.nix); the module merges it with the shared downloads.
# Loaded by custom.strata.modelFetch.package (writeShellApplication), which
# prepends the exports for STRATA_MODEL_MANIFEST, STRATA_MODEL_TARGET and
# STRATA_CHAT_TEMPLATE.
#
# Everything is pinned: each download is checked against the manifest's sha256
# and size, and the derived files are built by Strata's own preparation tools
# from those downloads. Re-running is safe — a file that already verifies is
# skipped, so an interrupted run (or a partial one) resumes where it left off.
#
# Layout produced (matches the paths the service's run config points at; the
# file names come from the manifest):
#   <target>/models/qwen4-35b-a3b/
#     <variant shard 1>.gguf                             raw shard 1 (download)
#     <variant mmproj>.gguf                              vision encoder (download)
#     Qwen4-35B-A3B-PLE-Q8_0.gguf                       PLE table     (download, shared)
#     trunk40-<variant>.gguf                             trunk view    (derived, from shard 1)
#     mtp-rt-<variant>-blk40/                            MTP runtime   (derived, from blk.40 of the
#                                                      trunk source; the directory name is the
#                                                      manifest's model.mtpRtDir)
#                         + draft_vocab.bin (the English/code draft subset, copied)
#     expert-profile-40x256-q4_k_xl.bin                 profile       (derived, shared)
#   <target>/packs/<variant pack>/                      expert-index pack (derived)
#                         tokenizer/chat_template.jinja gets the loop guard (derived step)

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
mtp_rt="$mdir/$(jq -r '.model.mtpRtDir // "mtp-rt-blk40"' "$manifest")"

# --- derived: the trunk source ----------------------------------------------

# Every variant's RCO-IQ3_XXS quantization matches gate and up types on every
# layer, so there is nothing for llama-quantize to realign and the trunk view
# is split from shard 1 directly (shard 2, the PLE n-gram table, is not
# downloaded at all). A manifest that ever needs the gate/up alignment step
# would re-add an align block and the llama-quantize branch here.
trunk_src="$shard1"

# --- derived: the 40-block trunk view (the engine's --native) ---------------

trunk40="$mdir/$trunk40_rel"
profile="$mdir/$profile_rel"

if ok_size "$trunk40" "$trunk40_size"; then
  log "trunk40: already present"
else
  log "trunk40: splitting the trunk view out of the trunk source"
  strata-qwen4-split --gguf "$trunk_src" --out "$trunk40"
  ok_size "$trunk40" "$trunk40_size" || die "trunk40: unexpected size after split"
fi

# --- derived: the expert-index pack (+ tokenizer) ---------------------------

if ok_file "$pack/index.txt" && ok_file "$pack/dense.bin" && ok_file "$pack/tokenizer/vocab.json"; then
  log "pack: already present"
else
  log "pack: building the expert-index pack"
  # --compat-bf16: the GSQ-RCO and RCO GGUFs store the small projections
  # quantized; the engine reads them as BF16, so the pack dequantizes them
  # (nearest-even, experts and the PLE table untouched). What the trial's pack
  # was built with.
  strata-iq-pack --gguf "$trunk40" --out "$pack" --compat-bf16
  ok_file "$pack/index.txt" || die "pack: iq_pack produced no index.txt"
  ok_file "$pack/tokenizer/vocab.json" || die "pack: no tokenizer built"
fi

# --- derived: the chat-template loop guard ----------------------------------

# The tokenizer template iq_pack exports is the stock Qwen4 template; the
# guard is the v2 rule already baked into the template the looping-fix repo
# ships (STRATA_CHAT_TEMPLATE), which Strata's packs have run since
# 2026-12-12. Place it over the pack's template instead of patching it:
# idempotent — skip if the template already carries the guard.
tpl="$pack/tokenizer/chat_template.jinja"
if [ ! -f "$tpl" ]; then
  die "chat template: $tpl is missing (the pack's tokenizer step should have built it)"
elif grep -q "guard_thinking" "$tpl"; then
  log "chat template: loop guard v2 already present"
else
  log "chat template: placing the loop guard v2 template"
  install -m644 "${STRATA_CHAT_TEMPLATE:?STRATA_CHAT_TEMPLATE is not set}" "$tpl"
  log "chat template: guarded"
fi

# --- derived: the MTP drafter runtime (the in-file blk.40 draft layer) -------

if ok_file "$mtp_rt/dense.bin" && ok_file "$mtp_rt/experts.bin"; then
  log "mtp-rt: already present"
else
  log "mtp-rt: packing the blk.40 draft layer out of the trunk source"
  # The file carries its draft layer as blk.40 (Q4_K, gate == up, untouched by
  # any gate/up alignment); --experts native packs it as it is (the route
  # upstream's setup takes for mtp_in_file builds — no sidecar download).
  strata-qwen4-mtp-rt --gguf "$trunk_src" --out "$mtp_rt" --experts native
  ok_file "$mtp_rt/dense.bin" || die "mtp-rt: produced no dense.bin"
  ok_file "$mtp_rt/experts.bin" || die "mtp-rt: produced no experts.bin"
fi

# --- derived: the drafter's token subset (copied beside the runtime) ---------

# The engine reads draft_vocab.bin in the MTP folder when it is there: the
# English/code subset (~110 MiB less VRAM, English/code answers 1-2% faster —
# what this host's workload is). Upstream's setup default is the CJK subset;
# this host takes the English one. Copied whenever it differs, so a re-run
# refreshes it even when the runtime itself is skipped.
vocab_src="$(dirname "$(command -v strata-qwen4-split)")/../share/strata/data/draft_vocab_en.bin"
if [ -f "$vocab_src" ] && ! cmp -s "$vocab_src" "$mtp_rt/draft_vocab.bin"; then
  log "draft vocab: copying the English/code subset"
  install -Dm644 "$vocab_src" "$mtp_rt/draft_vocab.bin"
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