# The pinned inputs of the GSQ-RCO IQ3_XXS run, and the layout the fetch+prepare
# script ({option}`custom.strata.modelFetch.package`) assembles under the state
# directory. Every download is pinned to an immutable revision and a sha256,
# and the derived files are produced from these inputs by Strata's own
# preparation tools, so the whole model reproduces byte for byte.
#
# Provenance:
#   - the trunk GGUF is ISTA-DASLab's GSQ-RCO IQ3_XXS of the base
#     Qwen4-35B-A3B (non-uniform mixed-precision, 3.25 bpw). Revision
#     57c1c9fe is the Dec-7 release with Qwen's updated draft layer — the
#     revision and the file pins upstream Strata's qwen4_family.py uses for
#     this build.
#   - the draft layer is blk.40 inside shard 1 (Q4_K, the last 576 MiB of the
#     file): there is no sidecar to download. qwen4_mtp_rt.py --experts native
#     packs it as it is into mtp-rt-blk40 (the route upstream's setup takes for
#     mtp_in_file builds).
#   - the vision encoder is the base model's mmproj-BF16 from unsloth's repo —
#     the pin upstream Strata uses for the GSQ-RCO builds (the ISTA repo's own
#     mmproj is tensor-identical to it; only header bytes differ). The Swift
#     fine-tune mmproj of the previous run does not match this trunk.
#   - the standalone PLE-Q8_0 table is unchanged: same bytes as ISTA's
#     ngram-Q8_0 (upstream says so), and already on disk from the previous
#     run — the fetch skips it.
#   - the expert profile is not a download at all: it is the deterministic
#     uniform profile qwen4_family.write_uniform_profile generates. The
#     (layer, expert) usage ranking is quant- and fine-tune-invariant.
#
# trunk40Size is the size upstream measured for this build's trunk view on the
# R9700 box (2026-12-07); the split must reproduce it, and the script dies if
# it does not.
#
# The DFlash2 drafter is RadixArk/Qwen4-35B-A3B-Dflash2 (Apache-2.0), the block-input
# tap checkpoint Strata's Qwen4 DFlash2 route uses; the repo, revision and every pin
# (raw files and the packed runtime) are Strata's own (terminal/strata_control/
# drafting.py QWEN4_*). The fetch packs the safetensors into the engine's Q4_0
# runtime, converts the selector codebooks to Q4_0 rows (the pack this engine reads:
# 405 MiB of VRAM against the MTP layer's 541 + 69), and verifies each step against
# those pins. The converted pack lands under <stateDir>/dflash2/, where the server
# looks for it (it derives the model data folder from --pack).
{
  model = {
    quant = "IQ3_XXS";
    # Directory under the state dir holding the model's files. The same
    # directory as the previous (Swift) run: the PLE table is reused, and the
    # new files sit beside the old ones under new names.
    dir = "models/qwen4-35b-a3b";
    # The trunk-only GGUF the engine loads as --native / --native-dense-gguf,
    # split out of shard 1 (40 trunk blocks; the in-file blk.40 MTP block is
    # dropped — it feeds the drafter runtime instead).
    trunk40File = "trunk40-GSQ-RCO-IQ3_XXS.gguf";
    trunk40Size = 15051128128;
    # The iq_pack build directory the engine loads as --pack (carries the
    # tokenizer/ the service points {option}`tokenizer` at).
    packDir = "packs/qwen4-35b-a3b-gsq-rco-iq3_xxs";
    # The uniform expert profile the engine loads as --expert-profile.
    profileFile = "expert-profile-40x256-q4_k_xl.bin";
    profileLayers = 40;
    profileExperts = 256;
    profileSize = 81944;
    profileSha256 = "2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c";
  };

  # The DFlash2 drafter pack the server reads (drafting QWEN4_* pins). The fetch
  # builds it from the df2Config/df2Weights downloads below; the intermediate Q4_0
  # pack is verified before the selector conversion and then dropped.
  dflash2 = {
    # Directory under the state dir: where the server looks for the pack (the model
    # data folder it derives from --pack, then dflash2/ beside it).
    dir = "dflash2";
    packFile = "qwen4-35b-a3b-dflash2.q4_0-selq4.pack";
    packSize = 222655488;
    packSha256 = "5998c27230a728413d0011a3f9522ea9f856b1ccd8d7f078c4a3335b62ff008b";
    q4PackSize = 405419008;
    q4PackSha256 = "0396fbc9a0569ec33e3890408491ccb1dc7e5c2fc5e771a58763293beed21d29";
  };

  # The raw downloads. The script builds each URL as
  # https://huggingface.co/<repo>/resolve/<rev>/<path>.
  files = [
    {
      id = "trunkShard1";
      repo = "ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF";
      rev = "57c1c9fe6aeb68330d48cbe970f17e514896ba88";
      path = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
      # The pins are the ones upstream Strata's qwen4_family.py records for
      # this build (size + SHA-256); the fetch verifies them after download.
      sha256 = "6c9edd5ee7913f23bb57160408b0f9c7acf9d92354b84dcaba7bdbc0a0e5b033";
      size = 15537914144;
      dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
    }
    {
      id = "mmproj";
      repo = "unsloth/Qwen4-35B-A3B-GGUF";
      rev = "252c8a4e6592fd0e6e9a603f0230eb55eddcbe5c";
      path = "mmproj-BF16.gguf";
      sha256 = "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e";
      size = 902822144;
      dest = "models/qwen4-35b-a3b/mmproj-base-BF16.gguf";
    }
    {
      id = "pleQ8";
      repo = "strata-engine/Qwen4-35B-A3B-Strata";
      rev = "7075570aadec5c33168c9295521d032bc2b83c48";
      path = "Qwen4-35B-A3B-PLE-Q8_0.gguf";
      sha256 = "d40e5a44c5859d1a9c215c219feb1108d212898f8f3b74565703e3147d7bbf56";
      size = 21760423792;
      dest = "models/qwen4-35b-a3b/Qwen4-35B-A3B-PLE-Q8_0.gguf";
    }
    {
      id = "df2Config";
      repo = "RadixArk/Qwen4-35B-A3B-Dflash2";
      rev = "e2d573467f835d61d460885e34eb2b0fdd52f187";
      path = "config.json";
      sha256 = "62812584d0cb5a1824a8141d7996cd546a97df952fe785a8e6e0c07e96a0801f";
      size = 2072;
      dest = "models/qwen4-35b-a3b/dflash2-src/config.json";
    }
    {
      id = "df2Weights";
      repo = "RadixArk/Qwen4-35B-A3B-Dflash2";
      rev = "e2d573467f835d61d460885e34eb2b0fdd52f187";
      path = "model.safetensors";
      sha256 = "50dd263ecee4e8e8ec26c1a7c3d3b9630450305483c35cad2f4b60cb7ad3dc9d";
      size = 790326352;
      dest = "models/qwen4-35b-a3b/dflash2-src/model.safetensors";
    }
    {
      id = "df2License";
      repo = "RadixArk/Qwen4-35B-A3B-Dflash2";
      rev = "e2d573467f835d61d460885e34eb2b0fdd52f187";
      path = "LICENSE";
      sha256 = "233865af62bb52d7674c43c1478f1744c9022aee9561085296fdfbc7d1b384ea";
      size = 11539;
      dest = "dflash2/LICENSE";
    }
  ];
}