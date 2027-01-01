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
# The two variants are keyed by the model name the API reports
# ({option}`custom.strata.modelName`):
#
#   - qwen4-35b-a3b-ud-q4_k_xl: unsloth/Qwen4-35B-A3B-GGUF's UD-Q4_K_XL of the
#     base model; revision e1bd2361 (main at pin time). The dynamic
#     quantization keeps the attention and small projections at Q8_0 and
#     quantizes the routed experts Q4_K–Q6_K by layer; the pinned shard's
#     header reports zero mismatched gate/up pairs.
#   - qwen4-35b-a3b-unbound-q4_k_m-paired:
#     nokeepai/Qwen4-35B-A3B-Unbound-GGUF's Q4_K_M-Paired of Qwen4 Unbound 2.0
#     (the uncensored fine-tune; Apache-2.0); revision 3da7f9fd (main at pin
#     time). The repo's plain Q4_K_M differs between the gate and up types on
#     11 blocks (its layouts/Q4_K_M.txt), which iq_pack refuses; the -Paired
#     build matches them on every block (layouts/Q4_K_M-Paired.txt).
#
# Both variants carry the same 911-tensor layout (40 trunk blocks + the
# in-file blk.40 MTP block; split.tensors.count 912 — the PLE n-gram table is
# shard 2's one tensor), and neither needs the gate/up alignment step: every
# variant's quantization matches gate and up types on every layer (a header
# parse of the pinned unsloth shard reports none; the Q4_K_M-Paired layout
# file lists matched types on every block and the pinned shard packs clean).
# So `align` is absent everywhere and the trunk view is split straight from
# shard 1; shard 2 (the PLE n-gram table) is not downloaded — it was only
# needed whole by llama-quantize, and Strata reads the PLE table from the
# separate Q8_0 download (byte-identical across runs, same sha).
#
# The draft layer is blk.40 inside shard 1 (Q4_0, Q4_K or Q5_K experts, gate ==
# up — the native-experts route's requirement); no sidecar download.
# qwen4_mtp_rt.py --experts native packs it into the variant's mtpRtDir.
#
# The vision encoder is each repo's own mmproj-BF16, each under its own
# destination in the model directory.
#
# maxContext is the model's native context (the GGUF's context_length); the
# module defaults {option}`custom.strata.maxContext` to it and a host may cap
# it lower.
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
  qwen4-35b-a3b-ud-q4_k_xl = {
    model = {
      name = "qwen4-35b-a3b-ud-q4_k_xl";
      quant = "UD-Q4_K_XL";
      arch = "qwen4exp_q4_lite";
      maxContext = 1048576;
      dir = "models/qwen4-35b-a3b";
      trunk40File = "trunk40-UNSLOTH-UD-Q4_K_XL.gguf";
      trunk40Size = 24502672512;
      packDir = "packs/qwen4-35b-a3b-unsloth-ud-q4_k_xl";
      mtpRtDir = "mtp-rt-unsloth-blk40-v2";
      mmprojFile = "mmproj-unsloth-BF16.gguf";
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
        repo = "unsloth/Qwen4-35B-A3B-GGUF";
        rev = "e1bd2361e113c6445bcacb4f1f9c8b99e46a2dda";
        path = "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf";
        sha256 = "a890a0e126b81d9718d67d35f848c6e92d63d25e34984d4d2d663cedb40fd9ce";
        size = 25096552544;
        dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf";
      }
      {
        id = "mmproj";
        repo = "unsloth/Qwen4-35B-A3B-GGUF";
        rev = "e1bd2361e113c6445bcacb4f1f9c8b99e46a2dda";
        path = "mmproj-BF16.gguf";
        sha256 = "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e";
        size = 902822144;
        dest = "models/qwen4-35b-a3b/mmproj-unsloth-BF16.gguf";
      }
    ];
  };

  qwen4-35b-a3b-unbound-q4_k_m-paired = {
    model = {
      name = "qwen4-35b-a3b-unbound-q4_k_m-paired";
      quant = "Q4_K_M-Paired";
      arch = "qwen4exp_q4_lite";
      maxContext = 1048576;
      dir = "models/qwen4-35b-a3b";
      trunk40File = "trunk40-UNBOUND-Q4_K_M-PAIRED.gguf";
      trunk40Size = 23498153248;
      packDir = "packs/qwen4-35b-a3b-unbound-q4_k_m-paired";
      mtpRtDir = "mtp-rt-unbound-q4_k_m-paired-blk40";
      mmprojFile = "mmproj-unbound-BF16.gguf";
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
        repo = "nokeepai/Qwen4-35B-A3B-Unbound-GGUF";
        rev = "3da7f9fd95397400b7971529408fd4bfa794a2a6";
        path = "Q4_K_M-Paired/Qwen4-35B-A3B-Unbound-Q4_K_M-Paired-00001-of-00002.gguf";
        sha256 = "039a69fb9fb8f6a915cbe1bc05d150fef00d95131bdeee7f1fb6776aa0c8b827";
        size = 23984939264;
        dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-Unbound-Q4_K_M-Paired-00001-of-00002.gguf";
      }
      {
        id = "mmproj";
        repo = "nokeepai/Qwen4-35B-A3B-Unbound-GGUF";
        rev = "3da7f9fd95397400b7971529408fd4bfa794a2a6";
        path = "mmproj-BF16.gguf";
        sha256 = "ad8175a6a4686560ecae30b82e1895525329eccd14ff7f798acbfb345ead4af7";
        size = 902821920;
        dest = "models/qwen4-35b-a3b/mmproj-unbound-BF16.gguf";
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
