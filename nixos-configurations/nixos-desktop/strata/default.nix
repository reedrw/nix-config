{ pkgs, lib, ... }:
let
  # The ROCm the engine is built against: TheRock 10.2 built from source, one
  # prefix standing in for every ROCm component. Its clang carries the GCC
  # prefix in a config file beside it, so the engine points CMAKE_HIP_COMPILER
  # at it directly.
  rocmTherock = pkgs.rocm-therock.override { amdgpuTarget = "gfx1030"; };
  rocmPackages = {
    clr = rocmTherock // { hipClangPath = "${rocmTherock}/lib/llvm/bin"; };
    hipblas = rocmTherock;
    hipblas-common = rocmTherock;
    hipblaslt = rocmTherock;
    rocblas = rocmTherock;
    rocprim = rocmTherock;
    hipcub = rocmTherock;
    rocm-device-libs = rocmTherock;
  };

  # Kickskii's gfx1031 fork of the engine (0.1.96): RDNA2 Wave32 parity fixes
  # over a newer tree, built with the fork's own q4_lite recipe
  # (tools/build_gfx1030_engines.sh): the MMQ prompt library with the RDNA2
  # dot-z and vector-copy options, native build.
  forkSrc = pkgs.fetchFromGitHub {
    owner = "Kickskii";
    repo = "Strata-gfx1031-fork";
    rev = "467f8b7d514dc9749497266e5332cd0452904e6b";
    hash = "sha256-deHhw3jWDPaQAkKtydVSUXOviwywEvnJn5mVP95zFvE=";
  };
  forkFlags = [
    (lib.cmakeBool "STRATA_PREFILL_MMQ" true)
    (lib.cmakeBool "STRATA_MMQ_VEC_COPY" true)
    (lib.cmakeBool "STRATA_MMQ_RDNA2_DOT_Z" true)
    (lib.cmakeBool "STRATA_BUILD_INKLING" false)
  ];

  # The rocBLAS prompt-GEMM tuning table for this card and TheRock's rocBLAS
  # (./rocblas/; regenerate with ./update-rocblas-tuning.sh after a ROCm bump).
  rocblasTuning = pkgs.runCommand "strata-rocblas-tuning" { } ''
    mkdir -p $out
    cp ${./rocblas}/*.txt $out/
  '';
in
{
  custom.strata = {
    enable = true;
    autoStart = true;
    lazyLoad = true;
    idleUnloadSeconds = 1200;
    port = 8989;
    host = "0.0.0.0";
    openFirewall = true;
    modelFetch.enable = true;
    enginePackage = (pkgs.strataPackages.engine.override {
      inherit rocmPackages;
      gpuTargets = [ "gfx1030" ];
      portable = false;
      extraCmakeFlags = forkFlags;
    }).overrideAttrs {
      version = "0.1.96";
      src = forkSrc;
    };
    # The Terminal's own version numbering (PRODUCT_VERSION, 0.2.44 in the fork)
    # is not the engine's, so it does not follow enginePackage.
    package = pkgs.strataPackages.terminal.overrideAttrs {
      version = "0.2.44";
      src = forkSrc;
    };
    modelVariant = "qwen4-35b-a3b-unbound-q4_k_m-paired";
    args = [
      "--expert-cache" "auto"
      "--prefill" "8192"
      "--vram-reserve-mib" "512"
      "--kv" "nvfp4"
      "--kv-resident" "32768"
      "--mmap-experts"
      "--ple-io" "direct"
      "--resident-budget-gib" "12"
      "--lookup-max-t" "8"
      "--pcie-frac" "0"
      "--vision"
      "--ram-keep-gib" "2"
      "--prompt-cache" "2"
      "--conversation-cache-mib" "2048"
      "--conversation-cache-min-tokens" "1024"
      "--conversation-cache-min-free-mib" "4096"
    ];
    maxContext = 524288;
    drafting = "mtp";
    mtpSpec = 6;
    mtpMinP = 0.6;
    learnedProfile = "/var/lib/strata/profiles/qwen4-35b-a3b-unbound-q4_k_m-paired.learned.bin";
    effort = "high";
    thinking = "on";
    gpu = 0;
    environment = {
      HIP_VISIBLE_DEVICES = "0";
      # gfx1030 + ROCm 10.x: the default 5 compute queues can stop being serviced
      # (https://github.com/ROCm/TheRock/issues/9306); three cost ~2% prompt speed.
      GPU_MAX_HW_QUEUES = "2";
      STRATA_ROCBLAS_TUNING = "${rocblasTuning}";
      STRATA_RESIDENT_PIN = "0";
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
      STRATA_EXPDEC_R = "1";
      STRATA_EXPDEC_MINB = "4";
      STRATA_EXPDEC_DOWN = "1";
      STRATA_EXPDEC_DR = "4";
      STRATA_EXPDEC_DRB = "0";
      STRATA_W32_FDOT2 = "1";
      STRATA_VERIFY_DEVICE_HITS = "1";
      STRATA_RDNA_KQ_GFX1030 = "1";
      STRATA_PROMPT_ATTN_RDNA2 = "1";
      STRATA_MULTI_BLOCK_ARGMAX = "1";
      STRATA_ARGMAX_ROWS = "1";
    };
    vision = {
      enable = true;
      threads = 8;
    };
  };

  custom.persistence.directories = [ "/var/lib/private/strata" ];
}
