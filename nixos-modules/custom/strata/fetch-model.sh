#! /usr/bin/env bash
# Fetch and prepare the selected Strata model variant into the state directory.
# The manifest is the one {option}`custom.strata.modelVariant`
# picks (model-manifest.nix); the module merges it with the shared downloads
# (Qwen4 variants only) and stamps the variant's family into it. Loaded by
# custom.strata.modelFetch.package (writeShellApplication), which prepends the
# exports for STRATA_MODEL_MANIFEST and STRATA_MODEL_TARGET.
#
# Everything is pinned: each download is checked against the manifest's sha256
# and size, and the derived files are built by Strata's own preparation tools
# from those downloads. Re-running is safe — a file that already verifies is
# skipped, so an interrupted run (or a partial one) resumes where it left off.
#
# The Qwen4 family's derived steps (the manifest's family is "qwen4"):
#   <target>/models/qwen4-35b-a3b/
#     <variant shard 1>.gguf                             raw shard 1 (download)
#     <variant mmproj>.gguf                              vision encoder (download)
#     Qwen4-35B-A3B-PLE-Q8_0.gguf                       PLE table     (download, shared)
#     trunk40-<variant>.gguf                             trunk view    (derived, from shard 1)
#     mtp-from-shard.gguf                                the in-file blk.40 draft layer as a sidecar
#     mtp-rt-<variant>-blk40/                            MTP runtime   (derived, from the sidecar;
#                                                      the directory name is the
#                                                      manifest's model.mtpRtDir)
#                         + draft_vocab.bin (the English/code draft subset, copied)
#     expert-profile-40x256-q4_k_xl.bin                 profile       (derived, shared)
#   <target>/packs/<variant pack>/                      expert-index pack (derived)
#                         tokenizer/chat_template.jinja gets the loop guard (derived step)
#   <target>/dflash2/dflash2-q4-q4.pack                 DFlash2 drafter pack (derived,
#                         from the shared RadixArk checkpoint download; the service
#                         names it with --draft-model when drafting = "dflash2")
#
# The nemochonk family's files are the model itself and its tokenizer sources.
# GGUF variants can declare sidecars extracted from a source pack.

manifest="${STRATA_MODEL_MANIFEST:?STRATA_MODEL_MANIFEST is not set}"
target="${STRATA_MODEL_TARGET:-/var/lib/strata}"
family="$(jq -r '.family // "qwen4"' "$manifest")"

log() { printf 'strata-fetch: %s\n' "$*"; }
die() { printf 'strata-fetch: error: %s\n' "$*" >&2; exit 1; }

# --- small checks ------------------------------------------------------------

ok_size() { [ -f "$1" ] && [ "$(stat -c %s "$1" 2>/dev/null)" = "$2" ]; }

ok_sha() {
  [ -f "$1" ] || return 1
  [ "$(sha256sum "$1" | cut -d' ' -f1)" = "$2" ]
}

ok_file() { [ -f "$1" ]; }

extract_range() { # source destination offset size sha256
  local src="$1" dest="$2" offset="$3" size="$4" sha="$5"
  if ok_file "$dest" && ok_size "$dest" "$size" && ok_sha "$dest" "$sha"; then
    log "$(basename "$dest"): already present"
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  dd if="$src" of="$dest" bs=1 skip="$offset" count="$size" 2>/dev/null \
    || die "$(basename "$dest"): extraction failed"
  if ! ok_size "$dest" "$size"; then
    die "$(basename "$dest"): extracted size mismatch"
  fi
  if ! ok_sha "$dest" "$sha"; then
    die "$(basename "$dest"): extracted checksum mismatch"
  fi
  log "$(basename "$dest"): extracted and verified"
}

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

# --- paths the derived steps use (Qwen4 family) ------------------------------

if [ "$family" != "qwen4" ]; then
  log "family $family: the files are the model, nothing to derive"
  source_pack="$(jq -r '.model.sourcePack // ""' "$manifest")"
  if [ -n "$source_pack" ]; then
    mdir_rel="$(jq -r '.model.dir' "$manifest")"
    prior_rel="$(jq -r '.model.priorFile' "$manifest")"
    prior_offset="$(jq -r '.model.priorOffset' "$manifest")"
    prior_size="$(jq -r '.model.priorSize' "$manifest")"
    prior_sha="$(jq -r '.model.priorSha256' "$manifest")"
    draft_rel="$(jq -r '.model.draftIdsFile' "$manifest")"
    draft_offset="$(jq -r '.model.draftOffset' "$manifest")"
    draft_size="$(jq -r '.model.draftSize' "$manifest")"
    draft_sha="$(jq -r '.model.draftSha256' "$manifest")"
    extract_range "$target/$source_pack" "$target/$mdir_rel/$prior_rel" "$prior_offset" "$prior_size" "$prior_sha"
    extract_range "$target/$source_pack" "$target/$mdir_rel/$draft_rel" "$draft_offset" "$draft_size" "$draft_sha"
  fi

  # The tokenizer serve reads is derived from the model's tokenizer sources
  # beside the pack. The converter refuses to write into a directory that holds
  # the Hugging Face tokenizer.json, so the sources and the output are two
  # directories (models/nemochonk/tokenizer -> models/nemochonk/serve-tokenizer).
  if [ "$family" = "nemochonk" ] && command -v strata-nemochonk-tokenizer >/dev/null 2>&1; then
    tok_src="$target/models/nemochonk/tokenizer"
    tok_out="$target/models/nemochonk/serve-tokenizer"
    if [ -f "$tok_out/vocab.json" ]; then
      log "tokenizer: already present"
    else
      log "tokenizer: converting the model's tokenizer sources"
      strata-nemochonk-tokenizer --dir "$tok_src" --out "$tok_out"
      ok_file "$tok_out/vocab.json" || die "tokenizer: conversion produced no vocab.json"
    fi
  fi
  log "making the model files world-readable"
  chmod -R a+rX "$target/models"
  log "done — $target is ready; start the service with: systemctl start strata"
  exit 0
fi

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

# Every variant's quantization matches gate and up types on every layer (each
# checked against its pinned shard), so there is nothing for llama-quantize to
# realign and the trunk view is split from shard 1 directly (shard 2, the PLE
# n-gram table, is not downloaded at all). A manifest that ever needs the
# gate/up alignment step would re-add an align block and the llama-quantize
# branch here.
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

# The chat template is not placed here: the service reads the guarded
# template straight from the store path via the profile's chat_template key
# (see default.nix), so a bump of the looping-fix rev needs no fetch run.

# --- derived: the MTP drafter runtime (the in-file blk.40 draft layer) -------

if ok_file "$mtp_rt/dense.bin" && ok_file "$mtp_rt/experts.bin"; then
  log "mtp-rt: already present"
else
  log "mtp-rt: packing the blk.40 draft layer out of the trunk source"
  # The file carries its draft layer as blk.40 (Q4_0, Q4_K or Q5_K experts,
  # gate == up, untouched by any gate/up alignment). The fork splits it out as
  # the drafter's sidecar and packs that (the tool takes the quant's own expert
  # types as they are); upstream packs the trunk's blk.40 directly.
  if command -v strata-mtp-qwen4-rt >/dev/null 2>&1; then
    strata-qwen4-split --gguf "$trunk_src" --mtp-out "$mdir/mtp-from-shard.gguf"
    strata-mtp-qwen4-rt --gguf "$mdir/mtp-from-shard.gguf" --out "$mtp_rt"
  else
    strata-qwen4-mtp-rt --gguf "$trunk_src" --out "$mtp_rt" --experts native
  fi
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

# --- derived: the DFlash2 drafter pack (the RadixArk checkpoint, packed Q4_0) ---

# The drafter the service runs when drafting = "dflash2": the RadixArk
# Qwen4-35B-A3B-Dflash2 checkpoint packed into the engine's runtime format.
# The service names it with --draft-model (see default.nix) and reads the
# block-input tap from the run config's dflash2 block; the MTP runtime above
# stays for the draft vocabulary the engine reads beside it.
dflash2_pack="$target/$(jq -r '.model.dflash2Pack' "$manifest")"
if ok_file "$dflash2_pack"; then
  log "dflash2 pack: already present"
else
  log "dflash2 pack: packing the drafter from the RadixArk checkpoint"
  strata-dflash2-pack "$target/dflash2/DFlash2-HF/model.safetensors" "$target/dflash2/DFlash2-HF/config.json" "$dflash2_pack" --q4_0
  ok_file "$dflash2_pack" || die "dflash2 pack: dflash2_pack produced no file"
fi

# --- derived: the uniform expert profile ------------------------------------

if ok_sha "$profile" "$profile_sha"; then
  log "profile: already present"
else
  log "profile: writing the uniform expert profile"
  # The fork's make_profile.py ranks every pair with no base; upstream's
  # write-profile generates the deterministic uniform profile directly.
  if command -v strata-make-profile >/dev/null 2>&1; then
    strata-make-profile --no-base --n-layer "$profile_layers" --n-expert "$profile_experts" --out "$profile"
  else
    strata-write-profile "$profile" "$profile_layers" "$profile_experts"
  fi
  ok_sha "$profile" "$profile_sha" || die "profile: checksum mismatch after generation"
fi

# --- finish ------------------------------------------------------------------

log "making the model files world-readable"
chmod -R a+rX "$target/models"
for d in packs dflash2; do
  [ -d "$target/$d" ] && chmod -R a+rX "$target/$d"
done

log "done — $target is ready; start the service with: systemctl start strata"