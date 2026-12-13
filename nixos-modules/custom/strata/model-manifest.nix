# The pinned inputs of the IQ3 (IQ3_XXS) run, and the layout the fetch+prepare
# script ({option}`custom.strata.modelFetch.package`) assembles under the state
# directory. Every download is pinned to an immutable revision and a sha256,
# and the derived files are produced from these inputs by Strata's own
# preparation tools, so the whole model reproduces byte for byte.
#
# Provenance:
#   - the trunk GGUF is Swift's own fine-tune quant, from ukisai's GGUF repo
#     (the Swift-Qwen4-35B-A3B release; the IQ3_XXS/ directory of the pinned
#     revision). Geometry matches the unsloth UD-IQ3_XXS this setup measured
#     (same 41 blocks, 256 experts, file_type 23); only the tensor order and
#     the (fine-tuned) weights differ.
#   - the MTP Q8_0 sidecar still comes from unsloth's GGUF repo: ukisai ships
#     no drafter, and the Swift file's own in-file MTP block (`blk.40.*`) is
#     stored Q4_K/IQ3_XXS, which `mtp_qwen4_rt.py` refuses (it wants Q8_0
#     experts) and the trunk split drops anyway. The base model's drafter
#     still drafts for the fine-tuned trunk; expect somewhat lower acceptance.
#   - the vision encoder is Swift's own mmproj-BF16 (the base model's, from
#     unsloth, does not match the fine-tune's projector).
#   - the standalone PLE-Q8_0 table comes from the official strata-engine repo
#     (the split tool reads `per_layer_token_embd` sizes from the trunk; the
#     engine reads the table at run time). It is independent of the quant.
#   - the expert profile is not a download at all: it is the deterministic
#     uniform profile qwen4_family.write_uniform_profile generates (the trial's
#     expert-profile-40x256-q4_k_xl.bin, whose bytes are that profile). The
#     (layer, expert) usage ranking is quant- and fine-tune-invariant.
#
# The raw files below are the only downloads; everything else the engine loads
# (the trunk40 view, the expert-index pack, the MTP runtime, the profile) is
# derived from them. The raw shard 1 and the sidecar are kept after
# preparation as the trial kept them; they are inputs to a re-preparation, not
# needed to serve, so deleting them afterwards only costs a re-download if the
# derived files are ever rebuilt.
{
  model = {
    quant = "IQ3_XXS";
    # Directory under the state dir holding the model's files.
    dir = "models/qwen4-35b-a3b";
    # The trunk-only GGUF the engine loads as --native / --native-dense-gguf,
    # split out of shard 1 (40 trunk blocks; the in-file MTP block is dropped).
    trunk40File = "trunk40-Swift-IQ3_XXS.gguf";
    # The exact size the split produces. Same method as the measured
    # trunk40-UD-IQ3_XXS.gguf (16,728,177,792, reproduced to the byte by
    # driving the pinned strata_gguf.GGUFWriter with the shard-1 header's
    # records), applied to the Swift header: same 1,021 output tensors, a
    # 128-byte smaller KV section.
    trunk40Size = 16728177664;
    # The iq_pack build directory the engine loads as --pack (carries the
    # tokenizer/ the service points {option}`tokenizer` at).
    packDir = "packs/swift-qwen4-35b-a3b-iq3_xxs";
    # The uniform expert profile the engine loads as --expert-profile. The trial
    # named it after the Q4_K_XL tier it was measured beside; the bytes are the
    # 40x256 uniform profile either way.
    profileFile = "expert-profile-40x256-q4_k_xl.bin";
    profileLayers = 40;
    profileExperts = 256;
    profileSize = 81944;
    profileSha256 = "2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c";
  };

  # The raw downloads. The script builds each URL as
  # https://huggingface.co/<repo>/resolve/<rev>/<path>.
  files = [
    {
      id = "trunkShard1";
      repo = "ukisai/Swift-Qwen4-35B-A3B-GGUF";
      rev = "660ec6cb76afef682697c24d03c331ee2d9c0d05";
      path = "IQ3_XXS/Swift-Qwen4-35B-A3B-IQ3_XXS-00001-of-00002.gguf";
      # The repo publishes no usable SHA256SUMS (its file covers the GSQ-RCO
      # quants only); the pins are the Hugging Face LFS oids, which for LFS
      # objects are the files' sha256 (verified against the pins the measured
      # unsloth setup made from the same oids).
      sha256 = "2cbb0c6a120f6e893e1e1f542cf1568068839faaae4f34928d56456e99e05740";
      size = 17214963680;
      dest = "models/qwen4-35b-a3b/Swift-Qwen4-35B-A3B-IQ3_XXS-00001-of-00002.gguf";
    }
    {
      id = "mtpSidecar";
      repo = "unsloth/Qwen4-35B-A3B-GGUF";
      rev = "85a51187d937d87d799be9a10fa30732ee31432c";
      path = "MTP/mtp-Qwen4-35B-A3B-Q8_0.gguf";
      sha256 = "397b01d27efe1fc0f3f53bafb33f9d4f065cb1c22d7e4b5d042823e03b571f89";
      size = 2006805984;
      dest = "models/qwen4-35b-a3b/mtp-Qwen4-35B-A3B-Q8_0.gguf";
    }
    {
      id = "mmproj";
      repo = "ukisai/Swift-Qwen4-35B-A3B-GGUF";
      rev = "660ec6cb76afef682697c24d03c331ee2d9c0d05";
      path = "mmproj-BF16.gguf";
      sha256 = "1cc9c43b7d4eaa61d72849cd96ea6c9d3728ddaf4b021ef5cb5a0afe010e013c";
      size = 902822016;
      dest = "models/qwen4-35b-a3b/mmproj-Swift-BF16.gguf";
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
  ];
}
