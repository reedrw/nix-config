# Strata on this host: QUASAR-QAT's quantization-aware (QAT) IQ3_XXS of
# UkisAI's Swift fine-tune of Qwen4-35B-A3B, 512K context, CPU vision, drafted
# with the in-file MTP layer (blk.40, packed into mtp-rt-blk40). The DFlash2
# pack the fetch still builds into dflash2/ (RadixArk/Qwen4-35B-A3B-Dflash2)
# stays on disk, unused. The fetch aligns the seven layers whose gate/up expert
# types differ (see the manifest) before the split. The model files live under
# /var/lib/strata (outside the store). `modelFetch` installs a one-shot
# service that downloads the pinned files (each checked against a sha256) and
# prepares them there; run it once
# with `systemctl start strata-model-fetch`, then start the server with
# `systemctl start strata` (not at boot: the expert cache holds the GPU while it
# runs). The files of the earlier runs (ISTA's IQ3_XXS, the UkisAI IQ3_S and
# QUASAR IQ3_S downloads) stay in the same directory under their old names;
# they are no longer referenced and can be deleted.
{
  # Model state and logs live under /var/lib/strata, which the service sees
  # through systemd's own StateDirectory bind mount. The persist mount lives at
  # /var/lib/private/strata (the DynamicUser layout): a DynamicUser with
  # StateDirectory= migrates any public /var/lib/strata it finds into
  # /var/lib/private, and a bind mount there cannot be renamed — the service
  # died with status 238/STATE_DIRECTORY (Device or resource busy). Mounting
  # the persistence at the private path leaves the public path free for
  # systemd to manage. Note: moving this path again makes
  # copy-existing-persist-paths prune the old one from the persist subvolume
  # on the next switch — it snapshots first, but move the data by hand.
  custom.persistence.directories = [ "/var/lib/private/strata" ];

  custom.strata = {
    enable = true;
    autoStart = true;
    lazyLoad = true;
    idleUnloadSeconds = 1200;
    port = 8989;
    # Off loopback so other tailnet nodes can reach it (the laptop's pi points
    # at it over tailscale). Strata answers any key when none is set, so this
    # exposes the API to anything the firewall lets in on 8989.
    host = "0.0.0.0";
    openFirewall = true;
    modelFetch.enable = true;
    # The engine is NoTensorStrata (fgroo/NoTensorStrata, release-20261219,
    # engine 0.1.70) — the RDNA2-tuned fork, in place of upstream 0.1.84: the
    # same pack, args and terminal, measured cold ~1,530 tok/s prefill at 10K
    # with nvfp4 KV against upstream's ~1,270, with decode unchanged. The
    # fork's own arch defaults trip the verify warm-up unless STRATA_HC_PERSIST
    # is left off: its poison probe's blocking D2H memcpy inside the verify
    # window's graph capture invalidates the capture (fixed by the engine
    # patch in nixos-modules/custom/strata/engine.nix; see the env block).
    engineVariant = "NoTensorStrata";
    modelName = "qwen4-35b-a3b-quasar-iq3_xxs";
    arch = "qwen4exp_q4_lite";
    tokenizer = "/var/lib/strata/packs/qwen4-35b-a3b-quasar-iq3_xxs/tokenizer";
    args = [
      "--pack" "/var/lib/strata/packs/qwen4-35b-a3b-quasar-iq3_xxs"
      "--native" "/var/lib/strata/models/qwen4-35b-a3b/trunk40-QUASAR-IQ3_XXS.gguf"
      "--native-dense-gguf" "/var/lib/strata/models/qwen4-35b-a3b/trunk40-QUASAR-IQ3_XXS.gguf"
      "--ple-gguf" "/var/lib/strata/models/qwen4-35b-a3b/Qwen4-35B-A3B-PLE-Q8_0.gguf"
      "--expert-profile" "/var/lib/strata/models/qwen4-35b-a3b/expert-profile-40x256-q4_k_xl.bin"
      "--expert-cache" "auto"
      # 8192: measured 1,773 tok/s prefill against 1,581 at 4096 (+12%) on a
      # 33K prompt; 16384 measures the same as 8192 (1,786) — no further gain.
      "--prefill" "8192"
      "--vram-reserve-mib" "512"
      # nvfp4: the KV format Qwen4-35B-A3B was trained with (the fork's default;
      # half of int8's memory, gate-tested on all four formats). Upstream's
      # engine has no such option.
      "--kv" "nvfp4"
      "--kv-resident" "32768"
      "--mmap-experts"
      "--ple-io" "direct"
      "--resident-budget-gib" "12"
      "--mtp" "/var/lib/strata/models/qwen4-35b-a3b/mtp-rt-blk40"
      "--spec" "3"
      "--vision"
      "--ram-keep-gib" "2"
      "--prompt-cache" "2"
    ];
    # 512K is inside Qwen4's native 1M window: no rope scaling (upstream
    # #9264 measured YaRN hurting this model; #8373 covers the engine's
    # false "past the trained 262144" warning).
    maxContext = 524288;
    # MTP drafting. DFlash2 measured ~81 tok/s against the MTP's ~90 on this
    # card (its draft acceptance is higher, 51% vs 41%, but its window is
    # slower); the fork engine also carries the --mtp/--spec args as written.
    drafting = "mtp";
    effort = "high";
    thinking = "on";
    gpu = 0;
    environment = {
      # HIP device 1 is the 7700X's iGPU (gfx1036), which the engine has no
      # code for; pin the dGPU. STRATA_RESIDENT_PIN as the trial's run config
      # has it.
      HIP_VISIBLE_DEVICES = "0";
      STRATA_RESIDENT_PIN = "0";
      # The fork's gfx1030 arch defaults, re-enabled by hand because the table
      # itself has to stay off: with STRATA_HC_PERSIST=1 the engine died in the
      # verify-window warm-up ("verify layer 0: native MMVQ launch: operation
      # failed due to a previous error during capture") — bisected to that one
      # default. The engine patch (hc-persist-capture.patch) makes the poison
      # probe capture-aware, so HC_PERSIST runs now. The last block is the
      # fork's q40 launcher env (its notstrata wrapper sets it), which the
      # upstream Terminal we launch with does not export.
      STRATA_GFX1030_DEFAULTS = "0";
      STRATA_HC_PERSIST = "1";
      STRATA_GDN_HEAD = "1";
      STRATA_GDN_PP = "2";
      STRATA_GDN_CONVL2 = "1";
      STRATA_GDN_NOY = "1";
      STRATA_CVEC_FUSE = "1";
      STRATA_FUSE_HITS = "1";
      STRATA_ROUTE_WIN = "1";
      STRATA_SMALL_UNR = "3";
      STRATA_GDN_SPLIT = "1";
      # The rest of the fork's q4_setup RDNA2 env block (the upstream Terminal
      # doesn't export it). STRATA_SPEC_PCUM is the switch STRATA_SPEC_PCUM_S1
      # below only applies under (without it, the floor is inert).
      STRATA_SPEC_PCUM = "1";
      STRATA_SPEC_PCUM_S1 = "0.20";
      STRATA_LOOKUP_CAP_T = "3";
      GPU_PINNED_MIN_XFER_SIZE = "1048576";
      MALLOC_MMAP_THRESHOLD_ = "268435456";
      MALLOC_TRIM_THRESHOLD_ = "4294967296";
      MALLOC_TOP_PAD_ = "268435456";
      STRATA_L3_LOOKAHEAD = "0";
      STRATA_PREFILL_EQUAL = "0";
      STRATA_SH_STREAM = "1";
      STRATA_EXPDEC = "1";
      STRATA_EXPDEC_R = "2";
      STRATA_EXPDEC_MINB = "4";
      STRATA_EXPDEC_DOWN = "1";
      STRATA_EXPDEC_DR = "4";
      STRATA_EXPDEC_DRB = "0";
      STRATA_W32_FDOT2 = "1";
      STRATA_RDNA_KQ_GFX1030 = "1";
      STRATA_MULTI_BLOCK_ARGMAX = "1";
      STRATA_ARGMAX_ROWS = "1";
    };
    vision = {
      enable = true;
      mmproj = "/var/lib/strata/models/qwen4-35b-a3b/mmproj-base-BF16.gguf";
      model = "/var/lib/strata/models/qwen4-35b-a3b/trunk40-QUASAR-IQ3_XXS.gguf";
      threads = 8;
    };
  };
}
