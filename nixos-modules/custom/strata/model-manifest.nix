# The pinned inputs of the Strata Qwen4-35B-A3B runs, one attrset entry per
# model variant, and the layout the fetch+prepare script
# ({option}`custom.strata.modelFetch.package`) assembles under the state
# directory. {option}`custom.strata.modelVariant` picks one; the module merges
# the chosen entry's `model` block and `files` with `shared` (the downloads
# every variant reuses) into the manifest the fetch script reads. Every download
# is pinned to an immutable revision and a
# sha256, and the derived files are produced from these inputs by Strata's own
# preparation tools, so each variant reproduces byte for byte.
#
# All three variants are the same Qwen4-35B-A3B shape at RCO-IQ3_XXS — the
# 3-bit size class the runs have used — differing only in the trunk GGUF they
# are quantized from:
#
#   - unbound: nokeepai/Qwen4-35B-A3B-Unbound-GGUF's RCO-IQ3_XXS of Qwen4
#     Unbound 2.0 (the uncensored fine-tune; Apache-2.0). Revision b2ee9424
#     (main at pin time; the repo's v2.0 release content); pins are the HF
#     tree API's, cross-checked against the repo's MANIFEST.tsv.
#   - swift: ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-GGUF's GSQ-RCO IQ3_XXS of the
#     Swift fine-tune (the reasoning-efficiency fine-tune that cuts thinking
#     tokens); revision 7c3e26bf.
#   - base: ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF's GSQ-RCO IQ3_XXS of the
#     base model; revision 38e9fe26.
#
# Each variant carries the same 911-tensor layout (40 trunk blocks + the
# in-file blk.40 MTP block; split.tensors.count 912 — the PLE n-gram table is
# shard 2's one tensor), and none needs the gate/up alignment step: RCO-IQ3_XXS
# matches gate and up types on every layer of all three (the repos'
# tensor-allocation files; the engine's own intake tool, run against the pinned
# revisions, reports zero mismatched pairs for the nokeepai file). So `align`
# is absent everywhere and the trunk view is split straight from shard 1; shard
# 2 (the 11.52 GB PLE n-gram table) is not downloaded — it was only needed
# whole by llama-quantize, and Strata reads the PLE table from the separate
# Q8_0 download (byte-identical across runs, same sha).
#
# The draft layer is blk.40 inside shard 1 (Q4_K, gate == up — the
# native-experts route's requirement); no sidecar download.
# qwen4_mtp_rt.py --experts native packs it into the variant's mtpRtDir.
#
# The vision encoder is each repo's own mmproj-BF16. The swift and base repos
# carry a byte-identical one (same LFS sha), so both point at the same
# destination under the model directory and only the first fetch downloads it.
#
# The expert profile is not a download — the deterministic uniform profile
# qwen4_family.write_uniform_profile generates; every variant uses the same
# file (same sha).
#
# trunk40Size per variant is the split tool's output size for that variant's
# shard 1, produced by running the pinned qwen4_split_gguf.py against the
# pinned shard. The script dies if a re-split does not reproduce the pin.
#
# Each variant also declares its chat template: the loop guard is made for the
# whole Qwen4-35B-A3B family, so every variant built from a Qwen4 trunk carries
# the guarded template; a variant from a different model would declare its own
# (or none, falling back to the pack's template).
{ loopingFixSrc, pkgs }:
let
  # Apply the tool-output sanitization patch to the upstream loopguard template.
  # The patch wraps tool results in <untrusted_tool_output> tags and injects a
  # policy into the system message. If the upstream template changes, the patch
  # will fail, alerting us to the change.
  sanitizedTemplate = pkgs.runCommand "qwen4-chat-template-sanitized.jinja" {
    nativeBuildInputs = [ pkgs.patch ];
  } ''
    cp ${loopingFixSrc}/templates/qwen4-chat-template.loopguard-v2.jinja ./template.jinja
    patch ./template.jinja ${./patches/sanitize-tool-output.patch}
    mv ./template.jinja $out
  '';
in {
  unbound = {
    model = {
      # The model id the API reports ({option}`custom.strata.modelName`).
      name = "qwen4-35b-a3b-unbound-rco-iq3_xxs";
      quant = "IQ3_XXS";
      # The model shape the server's engine-argument path picks
      # ({option}`custom.strata.arch`).
      arch = "qwen4exp_q4_lite";
      # Directory under the state dir holding the model's files. The same
      # directory for every variant: the PLE table and the expert profile are
      # shared, and each variant's files sit beside the others under their own
      # names.
      dir = "models/qwen4-35b-a3b";
      # The trunk-only GGUF the engine loads as --native / --native-dense-gguf,
      # split out of shard 1 (40 trunk blocks; the in-file blk.40 MTP block is
      # dropped — it feeds the drafter runtime instead).
      trunk40File = "trunk40-UNBOUND-RCO-IQ3_XXS.gguf";
      trunk40Size = 15051128096;
      # The iq_pack build directory the engine loads as --pack (carries the
      # tokenizer/ the service points {option}`tokenizer` at).
      packDir = "packs/qwen4-35b-a3b-unbound-rco-iq3_xxs-v2";
      # The MTP drafter runtime directory (qwen4_mtp_rt.py --experts native
      # output; the service points --mtp at it). Named per trunk so a re-run
      # cannot reuse another trunk's runtime.
      mtpRtDir = "mtp-rt-unbound-blk40-v2";
      # The vision encoder file under dir ({option}`vision`'s mmproj).
      mmprojFile = "mmproj-unbound-BF16.gguf";
      # The uniform expert profile the engine loads as --expert-profile.
      profileFile = "expert-profile-40x256-q4_k_xl.bin";
      profileLayers = 40;
      profileExperts = 256;
      profileSize = 81944;
      profileSha256 = "2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c";
      # The DFlash2 drafter pack the service names with --draft-model when
      # drafting = "dflash2"; the fetch script builds it from the shared
      # RadixArk checkpoint download (see shared.files).
      dflash2Pack = "dflash2/dflash2-q4-q4.pack";
      # No align block: RCO-IQ3_XXS carries matched gate/up types on every
      # layer (see the header comment), so there is nothing for llama-quantize
      # to fix and the trunk view comes from shard 1 directly.
    };

    chatTemplate = sanitizedTemplate;

    files = [
      {
        id = "trunkShard1";
        repo = "nokeepai/Qwen4-35B-A3B-Unbound-GGUF";
        rev = "b2ee9424ddd4a7fba9860d5cf76ce3efad6fba6a";
        path = "RCO-IQ3_XXS/Qwen4-35B-A3B-Unbound-RCO-IQ3_XXS-00001-of-00002.gguf";
        # The pins are the HF tree API's (size + LFS SHA-256); the fetch
        # verifies them after download.
        sha256 = "8b3012235fef234ce073292cbfff11ca6b153d0dc2ad52a93c09ed621c7ea286";
        size = 15537914112;
        dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-Unbound-RCO-IQ3_XXS-00001-of-00002.gguf";
      }
      {
        id = "mmproj";
        repo = "nokeepai/Qwen4-35B-A3B-Unbound-GGUF";
        rev = "b2ee9424ddd4a7fba9860d5cf76ce3efad6fba6a";
        path = "mmproj-BF16.gguf";
        sha256 = "ad8175a6a4686560ecae30b82e1895525329eccd14ff7f798acbfb345ead4af7";
        size = 902821920;
        dest = "models/qwen4-35b-a3b/mmproj-unbound-BF16.gguf";
      }
    ];
  };

  swift = {
    model = {
      name = "qwen4-35b-a3b-swift-gsq-rco-iq3_xxs";
      quant = "IQ3_XXS";
      arch = "qwen4exp_q4_lite";
      dir = "models/qwen4-35b-a3b";
      trunk40File = "trunk40-SWIFT-RCO-IQ3_XXS.gguf";
      trunk40Size = 15051128064;
      packDir = "packs/qwen4-35b-a3b-swift-gsq-rco-iq3_xxs";
      mtpRtDir = "mtp-rt-swift-blk40-v2";
      mmprojFile = "mmproj-gsq-BF16.gguf";
      profileFile = "expert-profile-40x256-q4_k_xl.bin";
      profileLayers = 40;
      profileExperts = 256;
      profileSize = 81944;
      profileSha256 = "2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c";
      dflash2Pack = "dflash2/dflash2-q4-q4.pack";
    };

    chatTemplate = sanitizedTemplate;

    files = [
      {
        id = "trunkShard1";
        repo = "ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-GGUF";
        rev = "7c3e26bf91a5d7614306330505bbfb381cc55022";
        path = "Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
        sha256 = "f16bc2bd2fec98d1b9157920e7d02cd7aa7aa5f6d7fa950d97e5a02ca3ec1a8c";
        size = 15537914080;
        dest = "models/qwen4-35b-a3b/Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
      }
      {
        id = "mmproj";
        repo = "ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-GGUF";
        rev = "7c3e26bf91a5d7614306330505bbfb381cc55022";
        path = "mmproj-Qwen4-35B-A3B-BF16.gguf";
        # Byte-identical to the base repo's mmproj (same LFS sha); both
        # variants point at the same destination, so only the first fetch
        # downloads it.
        sha256 = "93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a";
        size = 902822048;
        dest = "models/qwen4-35b-a3b/mmproj-gsq-BF16.gguf";
      }
    ];
  };

  base = {
    model = {
      name = "qwen4-35b-a3b-gsq-rco-iq3_xxs";
      quant = "IQ3_XXS";
      arch = "qwen4exp_q4_lite";
      dir = "models/qwen4-35b-a3b";
      trunk40File = "trunk40-BASE-RCO-IQ3_XXS.gguf";
      trunk40Size = 15051128128;
      packDir = "packs/qwen4-35b-a3b-gsq-rco-iq3_xxs";
      mtpRtDir = "mtp-rt-base-blk40-v2";
      mmprojFile = "mmproj-gsq-BF16.gguf";
      profileFile = "expert-profile-40x256-q4_k_xl.bin";
      profileLayers = 40;
      profileExperts = 256;
      profileSize = 81944;
      profileSha256 = "2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c";
      dflash2Pack = "dflash2/dflash2-q4-q4.pack";
    };

    chatTemplate = sanitizedTemplate;

    files = [
      {
        id = "trunkShard1";
        repo = "ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF";
        rev = "38e9fe264223145a2c0b52e77d569da0a1161e9f";
        path = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
        sha256 = "6c9edd5ee7913f23bb57160408b0f9c7acf9d92354b84dcaba7bdbc0a0e5b033";
        size = 15537914144;
        dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
      }
      {
        id = "mmproj";
        repo = "ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF";
        rev = "38e9fe264223145a2c0b52e77d569da0a1161e9f";
        path = "mmproj-Qwen4-35B-A3B-BF16.gguf";
        # Byte-identical to the swift repo's mmproj (same LFS sha); both
        # variants point at the same destination.
        sha256 = "93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a";
        size = 902822048;
        dest = "models/qwen4-35b-a3b/mmproj-gsq-BF16.gguf";
      }
    ];
  };

  # The variant-independent pieces: the downloads every variant reuses — the
  # PLE n-gram table (the base model's; Strata reads it from the separate Q8_0
  # file). The module merges these with the selected variant's own files.
  shared = {
    files = [
      {
        id = "pleQ8";
        repo = "strata-engine/Qwen4-35B-A3B-Strata";
        rev = "7075570aadec5c33168c9295521d032bc2b83c48";
        path = "Qwen4-35B-A3B-PLE-Q8_0.gguf";
        # Byte-identical to the copy nokeepai/Qwen4-35B-A3B-Unbound-Strata
        # carries (same sha256, same size): the PLE table is the base model's.
        sha256 = "d40e5a44c5859d1a9c215c219feb1108d212898f8f3b74565703e3147d7bbf56";
        size = 21760423792;
        dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-PLE-Q8_0.gguf";
      }
      # The DFlash2 drafter: the RadixArk Qwen4-35B-A3B-Dflash2 checkpoint the
      # fetch script packs into the engine's runtime format (dflash2_pack.py
      # --q4_0) under the pack name every variant's model block declares. The
      # service runs it when drafting = "dflash2" (--draft-model + the
      # block-input tap); the other drafters never read these two files.
      {
        id = "dflash2Cfg";
        repo = "RadixArk/Qwen4-35B-A3B-Dflash2";
        rev = "162f0a55c9d0649a91eaf7d4514df15f6c5c95c8";
        path = "config.json";
        sha256 = "62812584d0cb5a1824a8141d7996cd546a97df952fe785a8e6e0c07e96a0801f";
        size = 2072;
        dest = "dflash2/DFlash2-HF/config.json";
      }
      {
        id = "dflash2Weights";
        repo = "RadixArk/Qwen4-35B-A3B-Dflash2";
        rev = "162f0a55c9d0649a91eaf7d4514df15f6c5c95c8";
        path = "model.safetensors";
        sha256 = "50dd263ecee4e8e8ec26c1a7c3d3b9630450305483c35cad2f4b60cb7ad3dc9d";
        size = 790326352;
        dest = "dflash2/DFlash2-HF/model.safetensors";
      }
    ];
  };
}
