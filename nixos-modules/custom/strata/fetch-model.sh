#! /usr/bin/env bash
# Fetch and prepare the measured Strata IQ3 model into the state directory.
# Loaded by custom.strata.modelFetch.package (writeShellApplication), which
# prepends the exports for STRATA_MODEL_MANIFEST, STRATA_MODEL_TARGET and
# STRATA_LOOPGUARD_DIR.
#
# Everything is pinned: each download is checked against the manifest's sha256
# and size, and the derived files are built by Strata's own preparation tools
# from those downloads. Re-running is safe — a file that already verifies is
# skipped, so an interrupted run (or a partial one) resumes where it left off.
#
# Layout produced (matches the paths the service's run config points at):
#   <target>/models/qwen4-35b-a3b/
#     Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf  raw shard 1 (download)
#     mmproj-base-BF16.gguf                             vision encoder (download)
#     Qwen4-35B-A3B-PLE-Q8_0.gguf                       PLE table     (download)
#     trunk40-GSQ-RCO-IQ3_XXS.gguf                      trunk view    (derived)
#     mtp-rt-blk40/                                     MTP runtime   (derived, from blk.40 of shard 1)
#                         + draft_vocab.bin (the English/code draft subset, copied)
#     dflash2-src/                                      DFlash2 drafter download (config.json,
#                         model.safetensors; the repo's LICENSE goes beside the pack)
#     expert-profile-40x256-q4_k_xl.bin                 profile       (derived)
#   <target>/dflash2/                                   DFlash2 drafter pack (derived)
#                         qwen4-35b-a3b-dflash2.q4_0-selq4.pack + LICENSE — where the
#                         server looks for it (the data folder it derives from --pack)
#   <target>/packs/qwen4-35b-a3b-gsq-rco-iq3_xxs/       expert-index pack (derived)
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
trunk40="$mdir/$trunk40_rel"
profile="$mdir/$profile_rel"
mtp_rt="$mdir/mtp-rt-blk40"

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

# --- derived: the chat-template loop guard ----------------------------------

# The tokenizer template is the stock Qwen4 template iq_pack exported from the
# GGUF. The loop guard (apply_loopguard.py + loopguard.patch, vendored beside
# this script under STRATA_LOOPGUARD_DIR) cuts a replayed thinking block off at
# the second repeat of one of its short lines, so a looping block cannot
# propagate into the next one. Idempotent: skipped when the template already
# carries the guard. The applier places its three insertions by anchor lines and
# stops without writing if an anchor is missing or ambiguous — a changed
# template fails the fetch loudly instead of being silently skipped.
tpl="$pack/tokenizer/chat_template.jinja"
if [ ! -f "$tpl" ]; then
  die "chat template: $tpl is missing (the pack's tokenizer step should have built it)"
elif [[ "$(cat "$tpl")" == *trim_repeats* ]]; then
  log "chat template: loop guard already present"
else
  log "chat template: applying the loop guard"
  python3 "${STRATA_LOOPGUARD_DIR:?STRATA_LOOPGUARD_DIR is not set}/apply_loopguard.py" "$tpl" "$tpl.guarded" \
    || die "chat template: the loop guard could not be applied"
  mv "$tpl.guarded" "$tpl"
  log "chat template: guarded"
fi

# --- derived: the MTP drafter runtime (the in-file blk.40 draft layer) -------

if ok_file "$mtp_rt/dense.bin" && ok_file "$mtp_rt/experts.bin"; then
  log "mtp-rt: already present"
else
  log "mtp-rt: packing the blk.40 draft layer out of shard 1"
  # The GSQ-RCO file carries Qwen's updated draft layer as blk.40 (Q4_K);
  # --experts native packs it as it is (the route upstream's setup takes for
  # mtp_in_file builds — no sidecar download).
  strata-qwen4-mtp-rt --gguf "$shard1" --out "$mtp_rt" --experts native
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

# --- derived: the DFlash2 drafter pack (RadixArk/Qwen4-35B-A3B-Dflash2) -------

# The server finds the pack by deriving the model data folder from --pack (the
# folder above packs/ — this target) and looking under <target>/dflash2/; the
# engine reads the Q4_0-selector conversion (405 MiB of VRAM, against the MTP
# layer's 541 + 69). Built the way upstream's fetch builds it: pack the pinned
# safetensors into the Q4_0 runtime, verify it, convert the selector codebooks,
# verify the conversion. The raw download stays (a re-run re-packs without it);
# it can be deleted once the pack verifies.

df2_dir="$target/$(jq -r '.dflash2.dir' "$manifest")"
df2_pack="$df2_dir/$(jq -r '.dflash2.packFile' "$manifest")"
df2_pack_size="$(jq -r '.dflash2.packSize' "$manifest")"
df2_pack_sha="$(jq -r '.dflash2.packSha256' "$manifest")"
df2_q4_size="$(jq -r '.dflash2.q4PackSize' "$manifest")"
df2_q4_sha="$(jq -r '.dflash2.q4PackSha256' "$manifest")"
df2_st="$target/$(dest_of df2Weights)"
df2_cfg="$target/$(dest_of df2Config)"

if ok_sha "$df2_pack" "$df2_pack_sha"; then
  log "dflash2 pack: already present"
else
  log "dflash2 pack: packing the drafter out of the pinned safetensors"
  mkdir -p "$df2_dir"
  tmp_q4="$df2_dir/.q4_0-intermediate.pack"
  tmp_selq4="$df2_dir/.selq4-intermediate.pack"
  rm -f "$tmp_q4" "$tmp_selq4"

  strata-dflash2-pack "$df2_st" "$df2_cfg" "$tmp_q4" --q4_0 \
    || { rm -f "$tmp_q4" "$tmp_selq4"; die "dflash2 pack: the Q4_0 pack step failed"; }
  if ! ok_size "$tmp_q4" "$df2_q4_size" || ! ok_sha "$tmp_q4" "$df2_q4_sha"; then
    rm -f "$tmp_q4" "$tmp_selq4"
    die "dflash2 pack: the Q4_0 intermediate does not verify"
  fi

  strata-dflash2-pack --convert-selector "$tmp_q4" "$tmp_selq4" \
    || { rm -f "$tmp_q4" "$tmp_selq4"; die "dflash2 pack: the selector conversion failed"; }
  if ! ok_size "$tmp_selq4" "$df2_pack_size" || ! ok_sha "$tmp_selq4" "$df2_pack_sha"; then
    rm -f "$tmp_q4" "$tmp_selq4"
    die "dflash2 pack: the converted pack does not verify"
  fi

  mv "$tmp_selq4" "$df2_pack"
  rm -f "$tmp_q4"
  log "dflash2 pack: verified"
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
if [ -d "$target/dflash2" ]; then
  chmod -R a+rX "$target/dflash2"
fi

log "done — $target is ready; start the service with: systemctl start strata"