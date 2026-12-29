# custom.strata: Strata's inference server as a systemd service. Strata runs
# local models behind an OpenAI- and Anthropic-compatible API; this module
# compiles the engine, the picture reader and the Terminal from the same source
# tree — the one {option}`engineVariant` selects — so the whole stack is
# reproducible and survives garbage collection.
#
# ## Why the service does not hold the GPU at boot by default
#
# The service starts at boot by default, but the engine holds the GPU's expert
# cache only while the model is loaded, not merely while the service runs.
# `lazyLoad` is on by default: the engine and the vision encoder come up on the
# first request, so a boot-time service does not hold the GPU until something
# asks for it. `idleUnloadSeconds` releases the cache when idle, and
# `autoStart = false` is the blunter switch that leaves the whole service to
# `systemctl start strata`.
#
# ## Why the model files are not in the store
#
# A model is tens of GB of GGUF and pack files the user downloads; putting them
# in the store means re-downloading them per switch. They live under
# {option}`stateDir` (/var/lib/strata) as plain world-readable files; on a host
# that wipes its root, put them on storage that does, or add the path to the
# persistence config.
#
# ## Why DynamicUser
#
# The server and the engine need nothing but the GPU device nodes and the state
# directory; they run as a dynamic user with the `render` and `video` groups,
# under the usual sandbox. Keep the model files outside home directories.
#
# ## Why the config is generated
#
# `strata serve --profile` takes the run config `strata launch` writes; the
# module generates the same shape from the options, so the service keeps
# working across Strata updates, when the store paths inside a hand-written
# config would not.
#
# ## Why there is a runtime override
#
# The agent configures the server without an ldp: a run-config fragment in
# /var/lib/strata-runtime/override.json is deep-merged over the declared
# profile at every start (ExecStartPre), and `systemctl restart strata` makes
# it live (polkit lets wheel restart the unit without a password). The declared
# profile stays the source of truth: a switch that deploys a different one drops
# the fragment, so an agent's tweak never outlives the config it was made
# against.
{
  config,
  lib,
  pkgs,
  util,
  ...
}:
let
  cfg = config.custom.strata;
  # The local sources/ flake (importFlake style). `strata` and `NoTensorStrata`
  # are pinned to the revs the trial ran; `loopingFix` is pinned to the beta
  # branch's v2.1.1 commit and does not roll with update-sources.sh.
  sources = util.importFlake ./sources;
  strataSrc = sources.inputs.strata;
  loopingFixSrc = sources.inputs.loopingFix;

  # The engine version, read from a source tree so the package and the binary
  # cannot disagree (mirrors the logic in engine.nix).
  strataVersion = src:
    lib.head (
      builtins.match ''project\(strata VERSION ([^ ]*).*''
        (lib.findFirst (l: lib.hasPrefix "project(strata VERSION" l) "project(strata VERSION 0.0.0"
          (lib.splitString "\n" (builtins.readFile "${src}/engine/CMakeLists.txt")))
    );

  # The upstream engine build. The fork below reuses it and only repoints the
  # source and adds its fork-specific patch; flags and deps are shared.
  strataEngine = pkgs.callPackage ./engine.nix { inherit strataSrc; };
  prepTools = pkgs.callPackage ./prep-tools.nix { inherit strataSrc; inherit (strataEngine) version; };

  # The gfx1031 fork's own q4_lite recipe (tools/build_gfx1030_engines.sh):
  # the MMQ prompt library with the RDNA2 dot-z and vector-copy options, native
  # build. Shared by the fork's two ROCm builds below.
  gfx1031ForkFlags = [
    (lib.cmakeBool "STRATA_PREFILL_MMQ" true)
    (lib.cmakeBool "STRATA_MMQ_VEC_COPY" true)
    (lib.cmakeBool "STRATA_MMQ_RDNA2_DOT_Z" true)
    (lib.cmakeBool "STRATA_BUILD_INKLING" false)
  ];

  # The ROCm nightly the gfx1031ForkNightly engine is built against (see
  # ./rocm-nightly.nix): one prefix stands in for every ROCm component, and a
  # wrap teaches its clang where the host C++ runtime lives.
  rocmNightly = import ./rocm-nightly.nix { inherit pkgs; };
  nightlyClang = pkgs.runCommand "hipclang-nightly-wrap" { } ''
    mkdir -p $out/bin
    cat > $out/bin/clang++ <<WRAP
#!${pkgs.bash}/bin/bash
exec ${rocmNightly}/lib/llvm/bin/clang++ \
  -isystem ${pkgs.stdenv.cc.cc}/include/c++/16.2.0 \
  -isystem ${pkgs.stdenv.cc.cc}/include/c++/16.2.0/x86_64-unknown-linux-gnu \
  -isystem ${pkgs.glibc.dev}/include \
  -B${pkgs.stdenv.cc.cc}/lib/gcc/x86_64-unknown-linux-gnu/16.2.0 \
  -B${pkgs.glibc}/lib \
  -L${pkgs.stdenv.cc.cc}/lib/gcc/x86_64-unknown-linux-gnu/16.2.0 \
  -L${pkgs.stdenv.cc.cc.lib}/lib \
  -L${pkgs.glibc}/lib \
  "\$@"
WRAP
    chmod +x $out/bin/clang++
  '';
  nightlyRocmPackages = {
    clr = rocmNightly // { hipClangPath = "${nightlyClang}/bin"; };
    hipblas = rocmNightly;
    hipblas-common = rocmNightly;
    hipblaslt = rocmNightly;
    rocblas = rocmNightly;
    rocprim = rocmNightly;
    hipcub = rocmNightly;
    rocm-device-libs = rocmNightly;
  };

  # The engine packages, keyed by the sources-flake input they build from;
  # {option}`engineVariant` picks one. The fork overrideAttrs the upstream build.
  engines = {
    strata = strataEngine;
    NoTensorStrata = strataEngine.overrideAttrs (_: {
      src = sources.inputs.NoTensorStrata;
      version = strataVersion sources.inputs.NoTensorStrata;
      # hc-persist-capture.patch: the fork's STRATA_HC_PERSIST=1 default has
      # the hyper-connection poison probe issue a blocking cudaMemcpy inside a
      # capture, invalidating it; the patch skips the probe while capturing.
      # Fork-specific, so it lives here, not in engine.nix.
      patches = [ ./patches/hc-persist-capture.patch ];
    });
    # Kickskii's gfx1031 fork of NoTensorStrata (engine 0.1.96): RDNA2 Wave32
    # parity fixes over a much newer tree. Built with the fork's own q4_lite
    # recipe (tools/build_gfx1030_engines.sh): the MMQ prompt library with the
    # RDNA2 dot-z and vector-copy options, native build. The hc-persist capture
    # patch is not needed: the fork's launch path has no host-side probe inside
    # the capture.
    gfx1031Fork = pkgs.callPackage ./engine.nix {
      strataSrc = sources.inputs.gfx1031Fork;
      portable = false;
      extraCmakeFlags = gfx1031ForkFlags;
    };
    # The same fork against the ROCm nightly instead of nixpkgs' ROCm.
    gfx1031ForkNightly = pkgs.callPackage ./engine.nix {
      strataSrc = sources.inputs.gfx1031Fork;
      rocmPackages = nightlyRocmPackages;
      portable = false;
      extraCmakeFlags = gfx1031ForkFlags;
    };
  };

  # The model manifests, keyed by {option}`modelVariant` — one entry per model
  # variant, plus `shared` (the downloads every variant reuses). The selected
  # entry's `model` block and `files` are merged with `shared` into the manifest
  # {option}`modelFetch.package` downloads from (see ./model-manifest.nix).
  models = import ./model-manifest.nix { inherit loopingFixSrc pkgs; };
  modelVariants = lib.removeAttrs models [ "shared" ];
  selectedModel = models.${cfg.modelVariant};
  modelManifest = {
    inherit (selectedModel) model;
    files = models.shared.files ++ selectedModel.files;
  };

  # The paths the selected variant's manifest fixes, for the run config and
  # the option defaults the host does not have to spell out: the model
  # directory under the state dir, the shared PLE table's destination, and the
  # engine arguments that name the variant's files (--pack, --native, …).
  # {option}`args` carries the host's own arguments; the module prepends these.
  # The MTP runtime is the run config's `qwen4_mtp` key, not an argument: the
  # server writes --mtp <rt> --spec K --spec-min-p P from it at every start
  # (an --mtp in args as well would be a second copy).
  modelDir = "${stateDir}/${selectedModel.model.dir}";
  pleFile = (lib.head (lib.filter (f: f.id == "pleQ8") modelManifest.files)).dest;
  mtpRt = "${modelDir}/${selectedModel.model.mtpRtDir}";
  # The expert-cache residency plan: the static seed the manifest fixes, or the
  # learned profile the engine writes back (#477) once {option}`learnedProfile`
  # names one. The engine exits 1 on an --expert-profile it cannot read, so the
  # service seeds the learned file from the static one before the first start.
  seedProfile = "${modelDir}/${selectedModel.model.profileFile}";
  learnedOn = cfg.learnedProfile != null;
  learnedPath = if learnedOn then toString cfg.learnedProfile else "";
  modelArgs = [
    "--pack"
    "${stateDir}/${selectedModel.model.packDir}"
    "--native"
    "${modelDir}/${selectedModel.model.trunk40File}"
    "--native-dense-gguf"
    "${modelDir}/${selectedModel.model.trunk40File}"
    "--ple-gguf"
    "${stateDir}/${pleFile}"
    "--expert-profile"
    (if learnedOn then learnedPath else seedProfile)
  ];

  # The drafter's own arguments when drafting = "dflash2": the pack the server
  # runs (--draft-model) and the window option taken out of the host's arguments.
  # The server rewrites --spec at every start (the window it measures best for
  # the card); a --spec left in the generated arguments would override it, so the
  # host's --spec (tuned for the MTP drafter) is dropped here and the server's
  # window applies. The block-input tap goes in as the run config's dflash2 block
  # (the server reads it as --draft-tap); the MTP runtime key stays for the
  # draft vocabulary the engine reads beside the pack.
  withoutSpec =
    args:
    let
      go = rest: if rest == [ ] then [ ] else if builtins.elemAt rest 0 == "--spec" then go (lib.drop 2 rest) else [ (builtins.elemAt rest 0) ] ++ go (lib.drop 1 rest);
    in
    go args;
  dflash2On = cfg.drafting == "dflash2";
  hostArgs = if dflash2On then withoutSpec cfg.args else cfg.args;
  draftArgs = lib.optionals dflash2On [
    "--draft-model"
    "${stateDir}/${selectedModel.model.dflash2Pack}"
  ];
  # The host's --draft-conf, moved to the run config's user_args: the server's
  # DFlash2 path rebuilds the drafter flags and keeps only what user_args names,
  # so a --draft-conf left in args would be dropped for the default.
  draftConfOf =
    args:
    let
      found = builtins.filter (i: i != null) (builtins.genList (i: if builtins.elemAt args i == "--draft-conf" then i else null) (builtins.length args));
      idx = if found == [ ] then null else builtins.head found;
    in
    if idx == null then null else builtins.elemAt args (idx + 1);
  draftConf = draftConfOf cfg.args;
  # The learned residency plan: save what the adaptive tier counted into the
  # learned file every minute, and read it back on the next start.
  learnedArgs = lib.optionals learnedOn [
    "--expert-profile-save"
    learnedPath
    "--expert-profile-save-every"
    "1"
  ];
  mkdirBin = lib.getExe' pkgs.coreutils "mkdir";
  cpBin = lib.getExe' pkgs.coreutils "cp";

  # The service's own directory: logs, learned profiles, XDG state. Created by
  # StateDirectory at first start; the model files below it are the user's.
  stateDir = "/var/lib/strata";

  # The run config `strata serve --profile` starts the engine and the picture
  # reader from. Nulls are filtered out: the server reads every key with a
  # default, and a null would override one.
  engineSettings =
    lib.filterAttrs (
      _: v: v != null
    ) {
        exe = lib.getExe cfg.enginePackage;
        args = modelArgs ++ hostArgs ++ draftArgs ++ learnedArgs ++ [
          "--max-context"
          (toString cfg.maxContext)
        ];
        # The Qwen4 GGUF sidecar, as the run config names it (serve/qwen4_kind.py):
        # the runtime path and its window; the server writes the engine's
        # --mtp and --spec flags from these keys at every start.
        qwen4_mtp = mtpRt;
        qwen4_mtp_mode = "auto";
        qwen4_mtp_spec = cfg.mtpSpec;
        qwen4_mtp_min_p = cfg.mtpMinP;
        # The drafter's confidence, as the person's own option (see draftConf).
        user_args = lib.optionals (dflash2On && draftConf != null) [
          "--draft-conf"
          draftConf
        ];
        # Server-side settings the engine binary knows nothing about: they
        # go in as config keys, not args (args are forwarded to the engine).
        lazy_load = if cfg.lazyLoad then true else null;
        idle_unload_s = cfg.idleUnloadSeconds;
        # The Terminal resolves data/, serve/ and tools/ relative to its own
        # files; this is where it keeps them.
        cwd = "${cfg.package}/share/strata";
        inherit (cfg) tokenizer;
        # The guarded chat template, read straight from the store path: the
        # profile's chat_template key overrides the pack's template, so the
        # fetch script does not have to place a copy in the pack.
        chat_template = chatTemplate;
        model_name = cfg.modelName;
        # The model shape the server's engine-argument path picks (serve/
        # qwen4_kind.py); set for the Qwen4 packs, unset for the rest.
        inherit (cfg) arch;
        log = "${stateDir}/strata.log";
        inherit (cfg) port host;
        backend = "hip";
        inherit (cfg) drafting;
        # The DFlash2 drafter's tap: the pack reads the next layer's input after
        # its hyper-connection mix and norm (the RadixArk/Qwen4 checkpoint's
        # taps), not the layer output the pinned Flash-Next packs read. The
        # server passes it on as the engine's --draft-tap.
        dflash2 = if dflash2On then { tap = "block-input"; } else null;
        inherit (cfg) effort;
        inherit (cfg) thinking;
        # Which card the engine runs on, as `strata launch` records it. The
        # environment pins the same card for the ROCm runtime.
        inherit (cfg) gpu;
        gpus_asked = if cfg.gpu != null then true else null;
        env = cfg.environment // {
          STRATA_ROCBLAS_TUNING = "${rocblasTuning}";
        };
        vision =
          if cfg.vision.enable then
            {
              exe = lib.getExe cfg.visionPackage;
              mmproj = toString cfg.vision.mmproj;
              model = toString cfg.vision.model;
              # The CPU reader: the engine reserves no VRAM for it.
              gpu = false;
              max_tokens = cfg.vision.maxTokens;
              threads = cfg.vision.threads;
            }
          else
            null;
    };

  engineConfig = pkgs.writeText "strata-service.json" (builtins.toJSON engineSettings);

  # The rocBLAS prompt-GEMM tuning tables: the Terminal's shipped tables plus a
  # table calibrated on this host's ROCm build (see ./rocblas/). The engine
  # picks the file whose header matches the runtime rocBLAS (arch, version, OS,
  # library hash); a ROCm bump mismatches it and the engine falls back to
  # rocBLAS's own kernels.
  rocblasTuning =
    let
      shipped = "${cfg.package}/share/strata/tools/hip";
    in
    pkgs.runCommand "strata-rocblas-tuning" { } ''
      mkdir -p $out
      ${lib.optionalString (builtins.pathExists shipped) ''
        cp ${shipped}/*.txt $out/ 2>/dev/null || true
      ''}
      cp ${./rocblas}/*.txt $out/
    '';

  # The runtime override layer (see the header): the agent writes a fragment
  # into the runtime dir and restarts the unit; ExecStartPre deep-merges it over
  # the declared profile into /run, and the activation script below drops the
  # fragment whenever a switch deploys a different declared profile.
  runtimeOverrideDir = "/var/lib/strata-runtime";
  runtimeOverride = "${runtimeOverrideDir}/override.json";
  runtimeProfile = "/run/strata/profile.json";
  mergeRuntimeConfig = pkgs.writeShellApplication {
    name = "strata-runtime-merge";
    runtimeInputs = [ pkgs.jq pkgs.coreutils ];
    text = builtins.readFile ./merge-runtime-config.sh;
  };

  # The pinned inputs of the selected model variant, and the fetch+prepare
  # script that downloads them and builds the derived files under the state
  # directory (see ./model-manifest.nix and ./fetch-model.sh). All lazy: only a
  # host that opts into modelFetch builds them.
  modelManifestJson = pkgs.writeText "strata-model-manifest.json" (
    builtins.toJSON modelManifest
  );
  # The selected variant's guarded chat template, declared per variant in the
  # manifest; the service reads it straight from the store path via the
  # profile's chat_template key. A variant without one falls back to the pack's.
  chatTemplate = selectedModel.chatTemplate or null;
  modelFetchScript =
    let
      header = ''
        export STRATA_MODEL_MANIFEST=${lib.escapeShellArg modelManifestJson}
        export STRATA_MODEL_TARGET="''${STRATA_MODEL_TARGET:-${stateDir}}"
      '';
    in
    pkgs.writeShellApplication {
      name = "strata-fetch-model";
      runtimeInputs = [
        prepTools
        pkgs.curl
        pkgs.jq
        pkgs.coreutils
        pkgs.diffutils
      ];
      text = header + builtins.readFile ./fetch-model.sh;
    };
in
{
  options.custom.strata = {
    enable = lib.mkEnableOption "the Strata inference server";

    autoStart = lib.mkEnableOption "starting Strata at boot" // {
      default = true;
      defaultText = lib.literalMD "true";
      description = lib.mdDoc ''
        Whether the service starts at boot. On by default; the GPU is held by
        the loaded model, not the running service.
      '';
    };

    lazyLoad = lib.mkEnableOption ''
      starting the API with the model unloaded: the engine and the vision
      encoder start with the first request (the server's `lazy_load` config
      key; a CLI flag would reach the engine, which does not know it)
    '' // {
      default = true;
      defaultText = lib.literalMD "true";
    };

    idleUnloadSeconds = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      example = 600;
      description = lib.mdDoc ''
        Unload the model after this many seconds without requests (the
        server's `idle_unload_s` config key); the next request loads it
        again. Null never unloads.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      # The Terminal builds from the tree the selected engine variant builds
      # from, so the CLI and the engine are always the same source.
      default = pkgs.callPackage ./server.nix { strataSrc = engines.${cfg.engineVariant}.src; };
      defaultText = lib.literalExpression "pkgs.callPackage ./server.nix { strataSrc = engines.<engineVariant>.src; }";
      description = lib.mdDoc "The Strata Terminal (`strata serve`), built from the {option}`engineVariant` tree; carries no engine of its own.";
    };

    engineVariant = lib.mkOption {
      type = lib.types.str;
      default = "strata";
      example = "NoTensorStrata";
      description = lib.mdDoc ''
        Which engine variant to build: a key of the module's `engines`
        attrset. The default is the upstream `strata` build; override (e.g.
        `NoTensorStrata`) to build a fork (see ./sources/flake.nix). The
        Terminal ({option}`package`) builds from the same tree.
      '';
    };

    modelVariant = lib.mkOption {
      type = lib.types.enum (builtins.attrNames modelVariants);
      default = "unbound";
      example = "swift";
      description = lib.mdDoc ''
        Which model variant to serve and fetch: a key of the module's `models`
        attrset (see ./model-manifest.nix). Every variant is the same
        Qwen4-35B-A3B shape at RCO-IQ3_XXS; the variant picks the trunk GGUF,
        the expert-index pack, the MTP runtime and the vision encoder, and the
        fetch script downloads that variant's pins.
      '';
    };

    enginePackage = lib.mkOption {
      type = lib.types.package;
      default = engines.${cfg.engineVariant};
      defaultText = lib.literalExpression "engines.<engineVariant>";
      description = lib.mdDoc ''
        The inference engine. Override for another GPU target or model shape:
        `pkgs.callPackage ./engine.nix { gpuTargets = [ "gfx1100" ]; }`.
      '';
    };

    visionPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./vision.nix { strataEngine = cfg.enginePackage; };
      defaultText = lib.literalExpression "pkgs.callPackage ./vision.nix { strataEngine = cfg.enginePackage; }";
      description = lib.mdDoc "The CPU picture reader {option}`vision` runs, built from the tree {option}`enginePackage` pins.";
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      defaultText = lib.literalMD "``127.0.0.1``";
      description = lib.mdDoc ''
        Address the API binds to. Keep it on loopback unless the user asks for
        more; beyond it, put an API key in front (Strata answers any key a
        client sends when none is set).
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = lib.mdDoc "Port of the OpenAI (`/v1`) and Anthropic (`/v1/messages`) APIs.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = lib.mdDoc "Whether to open the Strata port in the firewall.";
    };

    modelName = lib.mkOption {
      type = lib.types.str;
      example = "qwen4-35b-a3b-gsq-rco-iq3_xxs";
      description = lib.mdDoc ''
        The model id the API reports. Defaults to the selected
        {option}`modelVariant`'s manifest name.
      '';
    };

    tokenizer = lib.mkOption {
      type = lib.types.str;
      example = "/var/lib/strata/packs/qwen4-35b-a3b-gsq-rco-iq3_xxs/tokenizer";
      description = lib.mdDoc ''
        The pack's tokenizer directory. Defaults to the selected variant's
        manifest pack directory.
      '';
    };

    args = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--expert-cache"
        "auto"
      ];
      description = lib.mdDoc ''
        The host's engine arguments (`strata --help`, or the run config of
        `strata launch`). The module prepends the selected variant's manifest
        path arguments (`--pack`, `--native`, `--native-dense-gguf`,
        `--ple-gguf`, `--expert-profile`) and appends `--max-context` from
        {option}`maxContext`.
      '';
    };

    maxContext = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4096;
      example = 524288;
      description = lib.mdDoc ''
        The served context size: the engine's `--max-context` (the engine's
        own default is 4096). Its own option so other modules can read it.
      '';
    };

    arch = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "qwen4exp_q4_lite";
      description = lib.mdDoc ''
        The model shape the server's engine-argument path picks. Defaults to
        the selected variant's manifest arch (the Qwen4 packs carry one);
        null for the rest.
      '';
    };

    drafting = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.enum [
          "auto"
          "mtp"
          "dflash2"
          "off"
        ]
      );
      default = null;
      description = lib.mdDoc ''
        Which drafter guesses tokens ahead. Unset leaves the choice to the
        server. With `mtp`, the sidecar comes from the selected variant's
        manifest (`qwen4_mtp`) and the window from {option}`mtpSpec`. With
        `dflash2` the server rewrites the engine arguments itself at every
        start (window, confidence and the block-input tap included) and reads
        the pack from the state directory's `dflash2/` — the folder it derives
        from the manifest's `--pack`. The stock Terminal drops HIP for the
        Qwen4 GGUF packs; the `dflash2-hip` patch in ./server.nix keeps it.
      '';
    };

    mtpSpec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      example = 3;
      description = lib.mdDoc ''
        The MTP drafter's window (the run config's `qwen4_mtp_spec`): how
        many tokens the engine guesses ahead. 3 on every card is the
        Terminal's default.
      '';
    };

    mtpMinP = lib.mkOption {
      type = lib.types.nullOr (lib.types.addCheck lib.types.float (x: x >= 0 && x <= 1));
      default = null;
      example = 0.6;
      description = lib.mdDoc ''
        Confidence threshold for extending an MTP verify window (the run
        config's `qwen4_mtp_min_p`, the engine's `--spec-min-p`): a draft
        below it ends the window. Null leaves the Terminal's default (0.5).
      '';
    };

    learnedProfile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/var/lib/strata/profiles/qwen4-35b-a3b.learned.bin";
      description = lib.mdDoc ''
        The expert-cache residency plan the engine learns (#477): with a path,
        `--expert-profile` reads it and `--expert-profile-save` writes what the
        adaptive tier counted into it every minute, so each start begins where
        the last ended. The service seeds the file from the variant's static
        profile before the first start (the engine exits 1 on an --expert-profile
        it cannot read). Null keeps the static profile read-only.
      '';
    };

    effort = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "high";
      description = lib.mdDoc "The reasoning effort requests that leave the field out get.";
    };

    thinking = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "on";
      description = lib.mdDoc "Whether thinking is on for requests that leave the field out.";
    };

    gpu = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.unsigned;
      default = null;
      example = 0;
      description = lib.mdDoc ''
        The card the engine runs on, recorded in the run config the way
        `strata launch` does. Pin the same card for the ROCm runtime through
        {option}`environment` (HIP_VISIBLE_DEVICES or a ROCR_VISIBLE_DEVICES
        UUID).
      '';
    };

    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        HIP_VISIBLE_DEVICES = "0";
      };
      description = lib.mdDoc "Environment of the server and the engine.";
    };

    engineSettings = lib.mkOption {
      type = lib.types.attrs;
      internal = true;
      readOnly = true;
      description = lib.mdDoc "The run config {option}`strata serve` starts the engine from, as an attribute set.";
    };

    vision = {
      enable = lib.mkEnableOption ''
        pictures: OpenAI image_url parts and Anthropic image blocks, read on
        the CPU by strata-vision and handed to the engine as embeddings
      '';

      mmproj = lib.mkOption {
        type = lib.types.nullOr (lib.types.either lib.types.package lib.types.str);
        default = null;
        description = lib.mdDoc "The model's vision encoder and projector (mmproj) file.";
      };

      model = lib.mkOption {
        type = lib.types.nullOr (lib.types.either lib.types.package lib.types.str);
        default = null;
        description = lib.mdDoc "The text model's GGUF, which the reader opens for the vocabulary only.";
      };

      maxTokens = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 300;
        description = lib.mdDoc "Most image tokens one picture becomes; 0 for no limit.";
      };

      threads = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = lib.mdDoc "CPU threads the reader uses; null leaves it to the reader.";
      };
    };

    modelFetch = {
      enable = lib.mkEnableOption ''
        a one-shot service that downloads the model and prepares it
      '';

      package = lib.mkOption {
        type = lib.types.package;
        default = modelFetchScript;
        defaultText = lib.literalMD "the fetch+prepare script built from ./model-manifest.nix";
        description = lib.mdDoc ''
          The script {option}`enable` installs as a one-shot service. It reads
          the pins of ./model-manifest.nix, downloads every file it is missing
          and checks its sha256, then runs Strata's preparation tools to build
          the trunk view, the expert-index pack, the MTP runtime and the expert
          profile. The chat template is not its concern: the service reads the
          guarded template straight from the store path (the profile's
          chat_template key). Re-running is safe: anything that already verifies
          is skipped.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    custom = {
      strata = {
        inherit engineSettings;

        # The selected variant's manifest fixes these; a host only overrides what
        # it wants to differ.
        modelName = lib.mkDefault selectedModel.model.name;
        tokenizer = lib.mkDefault "${stateDir}/${selectedModel.model.packDir}/tokenizer";
        arch = lib.mkDefault selectedModel.model.arch;
        vision.mmproj = lib.mkDefault "${modelDir}/${selectedModel.model.mmprojFile}";
        vision.model = lib.mkDefault "${modelDir}/${selectedModel.model.trunk40File}";
      };
    };

    # Passwordless `systemctl restart strata` for wheel: the agent changes the
    # runtime override and restarts the unit without an ldp (see the override
    # merge in ExecStartPre). Restart only — start/stop still ask.
    security.polkit.extraConfig = lib.mkBefore ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "strata.service" &&
            action.lookup("verb") == "restart" &&
            subject.isInGroup("wheel")) {
          return polkit.Result.YES;
        }
        return polkit.Result.NOT_HANDLED;
      });
    '';

    # The `strata` command (the Terminal CLI), next to the service that runs
    # `strata serve`: launch, monitor, fetch and friends are usable by hand.
    environment.systemPackages = [ cfg.package ];

    # Bare `strata monitor` auto-discovers only a `strata launch` server and
    # otherwise falls back to the engine's default port (8095), not this
    # service. Point the CLI at the service so `strata monitor` attaches
    # without flags in any login shell.
    environment.sessionVariables = {
      STRATA_URL = "http://127.0.0.1:${toString cfg.port}";
    };

    networking.firewall.allowedTCPPorts = lib.optionals cfg.openFirewall [
      cfg.port
    ];

    assertions = [
      {
        assertion = cfg.vision.enable -> cfg.vision.mmproj != null && cfg.vision.model != null;
        message = "custom.strata: vision.enable needs vision.mmproj and vision.model.";
      }
    ];

    systemd.services.strata = {
      description = "Strata inference server";
      documentation = [ "https://github.com/Niko1221/Strata" ];
      after = [ "network.target" ];
      wantedBy = lib.mkIf cfg.autoStart [ "multi-user.target" ];

      environment = {
        # The dynamic user has no home of its own; everything Strata writes
        # stays in the state directory.
        HOME = stateDir;
        XDG_CONFIG_HOME = "${stateDir}/config";
        XDG_STATE_HOME = "${stateDir}/state";
      }
      // cfg.environment;

      serviceConfig = {
        # The merge first, then seed the learned residency plan before the first
        # start: the engine exits 1 on an --expert-profile it cannot read.
        # cp -n keeps a learned file that already exists.
        ExecStartPre = [ (lib.escapeShellArgs [
          (lib.getExe mergeRuntimeConfig)
          engineConfig
          runtimeOverride
          runtimeProfile
        ])] ++ lib.optionals learnedOn [
          (lib.escapeShellArgs [ mkdirBin "-p" "${builtins.dirOf learnedPath}" ])
          (lib.escapeShellArgs [ cpBin "-n" seedProfile learnedPath ])
        ];
        ExecStart = lib.escapeShellArgs [
          (lib.getExe cfg.package)
          "serve"
          "--profile"
          runtimeProfile
        ];
        DynamicUser = true;
        RuntimeDirectory = [ "strata" ];
        StateDirectory = [
          "strata"
          "strata/config"
          "strata/state"
        ];
        WorkingDirectory = stateDir;
        # /dev/kfd and /dev/dri belong to these groups.
        SupplementaryGroups = [
          "render"
          "video"
        ];
        # The engine page-locks its RAM tier (experts, KV); without this the
        # mlock limit stops it at 8 MiB.
        LimitMEMLOCK = "infinity";
        # A swapped-out page turns a memory read on the token path into a disk
        # read. The engine sets oom_score_adj=200 on purpose: when memory runs
        # out it is shot first, and Restart brings it back.
        MemorySwapMax = 0;
        Restart = "on-failure";
        RestartSec = 30;
        # Loading the model fills the expert cache; minutes, not the default 90 s.
        TimeoutStartSec = 0;
        UMask = "0077";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
      };
    };

    # The declared profile wins: every switch that deploys a different one drops
    # the runtime override, so an agent's tweak never outlives the config it was
    # made against. The same declared path keeps it (a restart applies it).
    system.activationScripts.strata-runtime-override = lib.stringAfter [ "etc" ] ''
      runtime=${runtimeOverrideDir}
      mkdir -p "$runtime"
      chown root:users "$runtime" 2>/dev/null || true
      chmod 0775 "$runtime" 2>/dev/null || true
      marker="$runtime/.declared"
      if [ ! -f "$marker" ] || [ "$(cat "$marker")" != "${engineConfig}" ]; then
        rm -f "${runtimeOverride}"
        printf '%s\n' "${engineConfig}" > "$marker"
      fi
    '';

    # Manual: `systemctl start strata-model-fetch`. Deliberately not in any
    # target — it downloads tens of GiB and should be run on purpose.
    systemd.services.strata-model-fetch = lib.mkIf cfg.modelFetch.enable {
      description = "Fetch and prepare the Strata model into ${stateDir}";
      documentation = [ "https://github.com/Niko1221/Strata" ];
      # The fetch runs as root, outside the server's namespace: aim it at the
      # persist mount (/var/lib/private/strata), not the service's view of the
      # StateDirectory. See the persistence note in the host's strata.nix.
      environment.STRATA_MODEL_TARGET = "/var/lib/private/strata";
      serviceConfig = {
        Type = "exec";
        ExecStart = lib.getExe cfg.modelFetch.package;
      };
    };
  };
}
