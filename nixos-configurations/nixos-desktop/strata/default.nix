{ pkgs, lib, ... }:
let
  # The ROCm the engines are built against: TheRock 10.2 built from source, one
  # prefix standing in for every ROCm component. Its clang carries the GCC
  # prefix in a config file beside it, so the engines point CMAKE_HIP_COMPILER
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

  # The two engine forks, one per model. The fork is hardware-specific, so the
  # host pins it — source.nix carries the generic upstream tree.
  #
  # qwen4: Kickskii's gfx1031 fork (0.1.96), the RDNA2 Wave32 parity tree this
  # card has run qwen4 on; built with the fork's own q4_lite recipe (the MMQ
  # prompt library with the RDNA2 dot-z and vector-copy options, native build).
  kickskiiSrc = pkgs.fetchFromGitHub {
    owner = "Kickskii";
    repo = "Strata-gfx1031-fork";
    rev = "467f8b7d514dc9749497266e5332cd0452904e6b";
    hash = "sha256-deHhw3jWDPaQAkKtydVSUXOviwywEvnJn5mVP95zFvE=";
  };
  kickskiiEngineVersion = "0.1.96";
  kickskiiTerminalVersion = "0.2.44";
  qwen4Flags = [
    (lib.cmakeBool "STRATA_PREFILL_MMQ" true)
    (lib.cmakeBool "STRATA_MMQ_VEC_COPY" true)
    (lib.cmakeBool "STRATA_MMQ_RDNA2_DOT_Z" true)
    (lib.cmakeBool "STRATA_BUILD_INKLING" false)
  ];

  # nemochonk: NoTensorStrata (0.1.70), tuned for consumer AMD RDNA1/2 — the
  # fork that carries the NemoChonk runtime. Its engine is the standalone HIP
  # build; its Terminal serves the nemochonk family.
  noTensorSrc = pkgs.fetchFromGitHub {
    owner = "fgroo";
    repo = "NoTensorStrata";
    rev = "29bbfef90af105d63dda0c2b40b4499b36f4f332";
    hash = "sha256-RrWbHXGxU+00iuzHhj7Z9H0//WKgSIrywsjQzkaLmxw=";
  };
  noTensorEngineVersion = "0.1.70";
  noTensorTerminalVersion = "0.2.23";

  # The rocBLAS prompt-GEMM tuning table for this card and TheRock's rocBLAS
  # (./rocblas/; regenerate with ./update-rocblas-tuning.sh after a ROCm bump).
  rocblasTuning = pkgs.runCommand "strata-rocblas-tuning" { } ''
    mkdir -p $out
    cp ${./rocblas}/*.txt $out/
  '';

  # The card and allocator settings every model runs with.
  hostEnv = {
    HIP_VISIBLE_DEVICES = "0";
    # gfx1030 + ROCm 10.x: the default 5 compute queues can stop being serviced
    # (https://github.com/ROCm/TheRock/issues/9306); three cost ~2% prompt speed.
    GPU_MAX_HW_QUEUES = "2";
    GPU_PINNED_MIN_XFER_SIZE = "1048576";
    MALLOC_MMAP_THRESHOLD_ = "268435456";
    MALLOC_TRIM_THRESHOLD_ = "4294967296";
    MALLOC_TOP_PAD_ = "268435456";
  };

  # One preset per model: its engine and Terminal (a matched pair from one
  # tree), which variant to serve, the engine arguments, the drafter, the
  # tuning environment, vision. Switching models is switching `active` below;
  # the module merges the selected preset's environment under the variant's own
  # env (the nemochonk knobs come from the manifest).
  modelConfigs = {
    qwen4 = {
      modelVariant = "qwen4-35b-a3b-unbound-q4_k_m-paired";
      enginePackage = (pkgs.strataPackages.engine.override {
        inherit rocmPackages;
        gpuTargets = [ "gfx1030" ];
        portable = false;
        extraCmakeFlags = qwen4Flags;
      }).overrideAttrs {
        version = kickskiiEngineVersion;
        src = kickskiiSrc;
      };
      package = pkgs.strataPackages.terminal.overrideAttrs {
        version = kickskiiTerminalVersion;
        src = kickskiiSrc;
      };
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
      drafting = "mtp";
      mtpSpec = 6;
      mtpMinP = 0.6;
      learnedProfile = "/var/lib/strata/profiles/qwen4-35b-a3b-unbound-q4_k_m-paired.learned.bin";
      environment = hostEnv // {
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

    # The fork's NemoChonk-Nano 95B-A7B. The module prepends the variant's
    # --model/--dmtp5/--vision and appends --ctx; these are the memory and
    # drafter knobs the fork's serve profile uses. The STRATA_NEMOCHONK_* knobs
    # come from the manifest's env, merged under here.
    nemochonk = {
      modelVariant = "nemochonk-nano-95b-a7b-ultra-iq3xxs-mx-prior";
      # The GGUF variant uses the engine's MX trunk conversion and external sidecars.
      maxContext = 1048567;
      nemochonkEnginePackage = (pkgs.strataPackages.engine-nemochonk.override {
        inherit rocmPackages;
        gpuTargets = [ "gfx1030" ];
      }).overrideAttrs {
        version = noTensorEngineVersion;
        src = noTensorSrc;
      };
      package = pkgs.strataPackages.terminal.overrideAttrs {
        version = noTensorTerminalVersion;
        src = noTensorSrc;
      };
      args = [
        "--vram-reserve-mib" "2048"
        "--cpu-experts" "12"
      ];
      environment = hostEnv // {
        STRATA_NEMOCHONK_HIP_LDS_ROWS_PER_WARP = "4";
        STRATA_NEMOCHONK_OVERLAP = "1";
        STRATA_NEMOCHONK_SH_EARLY = "1";
        STRATA_NEMOCHONK_PF_CPU = "8";
        STRATA_NEMOCHONK_RDNA2_W8P = "128";
      };
      vision = {
        enable = true;
      };
    };
  };

  # The model to run. Switch between the presets above by changing this.
  active = "nemochonk";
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
    effort = "high";
    thinking = "on";
    gpu = 0;
  } // modelConfigs.${active};

  custom.persistence.directories = [ "/var/lib/private/strata" ];
}
