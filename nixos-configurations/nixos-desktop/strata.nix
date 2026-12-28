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
    engineVariant = "gfx1031Fork";
    modelVariant = "unbound";
    args = [
      "--expert-cache" "auto"
      "--prefill" "8192"
      "--vram-reserve-mib" "512"
      "--kv" "nvfp4"
      "--kv-resident" "32768"
      "--mmap-experts"
      "--ple-io" "direct"
      "--resident-budget-gib" "12"
      "--draft-conf" "0.30"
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
    drafting = "dflash2";
    mtpSpec = 3;
    learnedProfile = "/var/lib/strata/profiles/qwen4-35b-a3b-unbound-rco-iq3_xxs.learned.bin";
    effort = "high";
    thinking = "on";
    gpu = 0;
    environment = {
      HIP_VISIBLE_DEVICES = "0";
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
