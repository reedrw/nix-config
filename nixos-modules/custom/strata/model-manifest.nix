# The pinned inputs of the QUASAR QAT Swift IQ3_XXS run, and the layout the
# fetch+prepare script ({option}`custom.strata.modelFetch.package`) assembles
# under the state directory. Every download is pinned to an immutable revision
# and a sha256, and the derived files are produced from these inputs by Strata's
# own preparation tools (and llama-quantize for the gate/up alignment), so the
# whole model reproduces byte for byte.
#
# Provenance:
#   - trunk GGUF: QUASAR-QAT's QAT IQ3_XXS of ukisai's Swift fine-tune of
#     Qwen4-35B-A3B (the reasoning-efficiency fine-tune that cuts thinking
#     tokens) at the 3-bit size class; same 911-tensor layout as the GSQ-RCO
#     builds (40 trunk blocks + the in-file blk.40 MTP block). Revision
#     175f3e4f; pins are the HF tree API's.
#   - gate/up alignment — QUASAR's QAT allocation sets ffn_gate_exps.weight to
#     a different type than ffn_up_exps.weight on 7 of 40 layers (blk.2/8/9/26,
#     blk.17/21, blk.39); the engine's expert formats need one type for the
#     gate+up pair, so iq_pack refuses those layers. The fetch rewrites exactly
#     those seven gate tensors to their up tensor's type with llama-quantize
#     (align.targets) — all upgrades, no precision lost; align.imatrix supplies
#     the all-ones imatrix entries the IQ3_XXS targets demand.
#   - shard 2 (the 11.52 GB PLE n-gram table) is downloaded only because
#     llama-quantize loads the model whole; Strata reads the PLE table from the
#     separate Q8_0 download.
#   - draft layer: blk.40 inside shard 1 (Q4_K); no sidecar download.
#     qwen4_mtp_rt.py --experts native packs it into mtp-rt-blk40.
#   - vision encoder: the base model's mmproj-BF16 from unsloth's repo (the pin
#     upstream Strata uses; QUASAR's own mmproj is the same tower).
#   - expert profile: not a download — the deterministic uniform profile
#     qwen4_family.write_uniform_profile generates.
#
# trunk40Size is 15,129,534,208 B — the split tool's output size for the
# aligned file; the seven requantized gates add exactly
# 4×16,777,216 + 2×12,582,912 + 12,582,912 = 104,857,600 B over the unaligned
# trunk. The script dies if the split does not reproduce the pin.
#
# The DFlash2 drafter is RadixArk/Qwen4-35B-A3B-Dflash2 (Apache-2.0), pinned by
# Strata's own drafting.py QWEN4_*; the fetch packs the safetensors into the
# engine's Q4_0 runtime, converts the selector codebooks, verifies each step,
# and lands the pack under <stateDir>/dflash2/.
{
  model = {
    quant = "IQ3_XXS";
    # Directory under the state dir holding the model's files. The same
    # directory as the earlier runs: the PLE table and the mmproj are reused,
    # and the new files sit beside the old ones under new names.
    dir = "models/qwen4-35b-a3b";
    # The trunk-only GGUF the engine loads as --native / --native-dense-gguf,
    # split out of the aligned file (40 trunk blocks; the in-file blk.40 MTP
    # block is dropped — it feeds the drafter runtime instead).
    trunk40File = "trunk40-QUASAR-IQ3_XXS.gguf";
    trunk40Size = 15129534208;
    # The iq_pack build directory the engine loads as --pack (carries the
    # tokenizer/ the service points {option}`tokenizer` at).
    packDir = "packs/qwen4-35b-a3b-quasar-iq3_xxs";
    # The uniform expert profile the engine loads as --expert-profile.
    profileFile = "expert-profile-40x256-q4_k_xl.bin";
    profileLayers = 40;
    profileExperts = 256;
    profileSize = 81944;
    profileSha256 = "2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c";
    # The gate/up alignment (see the header comment): the single-file GGUF
    # llama-quantize writes from both shards with `targets` applied, and the
    # file's size, so the fetch detects a truncated run. `targets` names the
    # tensors whose type changes (to the type their up tensor already has);
    # `imatrix` the tensors whose target type needs an importance-matrix entry
    # (uniform all-ones, written by quasar-align.py from the shard headers).
    align = {
      file = "quasar-iq3xxs-aligned.gguf";
      size = 27149652704;
      targets = {
        "blk.2.ffn_gate_exps.weight" = "iq3_xxs";
        "blk.8.ffn_gate_exps.weight" = "iq3_xxs";
        "blk.9.ffn_gate_exps.weight" = "iq3_xxs";
        "blk.17.ffn_gate_exps.weight" = "q3_K";
        "blk.21.ffn_gate_exps.weight" = "q3_K";
        "blk.26.ffn_gate_exps.weight" = "iq3_xxs";
        "blk.39.ffn_gate_exps.weight" = "iq3_s";
      };
      imatrix = [
        "blk.2.ffn_gate_exps.weight"
        "blk.8.ffn_gate_exps.weight"
        "blk.9.ffn_gate_exps.weight"
        "blk.26.ffn_gate_exps.weight"
      ];
    };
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
      repo = "QUASAR-QAT/Swift-Qwen4-35B-A3B-GGUF";
      rev = "175f3e4f7a275f3e3ff558476875288f751535bb";
      path = "Swift-Qwen4-35B-A3B-QUASAR-IQ3_XXS-00001-of-00002.gguf";
      # The pins are the HF tree API's (size + LFS SHA-256); the fetch verifies
      # them after download.
      sha256 = "84299c603c221835d7802cf0da056233372be1c673587971dbb34f3a92dafdda";
      size = 15524537056;
      dest = "models/qwen4-35b-a3b/Swift-Qwen4-35B-A3B-QUASAR-IQ3_XXS-00001-of-00002.gguf";
    }
    {
      id = "trunkShard2";
      repo = "QUASAR-QAT/Swift-Qwen4-35B-A3B-GGUF";
      rev = "175f3e4f7a275f3e3ff558476875288f751535bb";
      path = "Swift-Qwen4-35B-A3B-QUASAR-IQ3_XXS-00002-of-00002.gguf";
      # The PLE n-gram table; needed whole by llama-quantize (see the header
      # comment), not read by Strata.
      sha256 = "284ea28302b1c18dba1d0d30aa8cbdd687597cd55d829f044adaf967d1555172";
      size = 11520261056;
      dest = "models/qwen4-35b-a3b/Swift-Qwen4-35B-A3B-QUASAR-IQ3_XXS-00002-of-00002.gguf";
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