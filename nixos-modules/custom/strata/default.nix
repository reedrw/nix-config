# custom.strata: Strata's inference server as a systemd service. Strata runs
# local models behind an OpenAI- and Anthropic-compatible API; this module
# compiles the engine, the picture reader and the Terminal from Strata's source
# (the flake input `strata`), so the whole stack is reproducible and survives
# garbage collection.
#
# ## Why the service is not started at boot by default
#
# The engine fills the GPU with its expert cache for as long as it runs, so on
# a desktop it starves games and other GPU users. `autoStart = false` leaves it
# to `systemctl start strata`.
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
{
  config,
  lib,
  pkgs,
  util,
  ...
}:
let
  cfg = config.custom.strata;
  # The local sources/ flake (importFlake style), pinned to the revs the trial
  # ran: `strata` is upstream, `NoTensorStrata` the RDNA2-tuned fork.
  sources = util.importFlake ./sources;
  strataSrc = sources.inputs.strata;

  # The engine version, read from a source tree so the package and the binary
  # cannot disagree (mirrors the logic in engine.nix).
  strataVersion = src:
    let
      line = lib.findFirst (l: lib.hasPrefix "project(strata VERSION" l) "project(strata VERSION 0.0.0"
        (lib.splitString "\n" (builtins.readFile "${src}/engine/CMakeLists.txt"));
    in
    builtins.elemAt (lib.splitString " " line) 2;

  # The upstream engine build. The fork below reuses it and only repoints the
  # source and adds its fork-specific patch; flags and deps are shared.
  strataEngine = pkgs.callPackage ./engine.nix { inherit strataSrc; };

  # The engine packages, keyed by the sources-flake input they build from;
  # {option}`engineVariant` picks one. The fork overrideAttrs the upstream build.
  engines = {
    strata = strataEngine;
    NoTensorStrata = strataEngine.overrideAttrs (prev: {
      src = sources.inputs.NoTensorStrata;
      version = strataVersion sources.inputs.NoTensorStrata;
      # hc-persist-capture.patch: the fork's STRATA_HC_PERSIST=1 default has
      # the hyper-connection poison probe issue a blocking cudaMemcpy inside a
      # capture, invalidating it; the patch skips the probe while capturing.
      # Fork-specific, so it lives here, not in engine.nix.
      patches = [ ./hc-persist-capture.patch ];
    });
  };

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
        args = cfg.args ++ [
          "--max-context"
          (toString cfg.maxContext)
        ];
        # Server-side settings the engine binary knows nothing about: they
        # go in as config keys, not args (args are forwarded to the engine).
        lazy_load = if cfg.lazyLoad then true else null;
        idle_unload_s = cfg.idleUnloadSeconds;
        # The Terminal resolves data/, serve/ and tools/ relative to its own
        # files; this is where it keeps them.
        cwd = "${cfg.package}/share/strata";
        inherit (cfg) tokenizer;
        model_name = cfg.modelName;
        # The model shape the server's engine-argument path picks (serve/
        # qwen4_kind.py); set for the Qwen4 packs, unset for the rest.
        inherit (cfg) arch;
        log = "${stateDir}/strata.log";
        inherit (cfg) port host;
        backend = "hip";
        inherit (cfg) drafting;
        inherit (cfg) effort;
        inherit (cfg) thinking;
        # Which card the engine runs on, as `strata launch` records it. The
        # environment pins the same card for the ROCm runtime.
        inherit (cfg) gpu;
        gpus_asked = if cfg.gpu != null then true else null;
        env = cfg.environment;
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

  # The pinned inputs of the measured IQ3 model, and the fetch+prepare script
  # that downloads them and builds the derived files under the state directory
  # (see ./model-manifest.nix and ./fetch-model.sh). All lazy: only a host that
  # opts into modelFetch builds them.
  modelManifestJson = pkgs.writeText "strata-model-manifest.json" (
    builtins.toJSON (import ./model-manifest.nix)
  );
  # The chat-template loop guard, vendored byte-for-byte from
  # clothes-pin/Qwen4-35B-A3B-NVFP4-Strata's chat-template/ directory:
  #   loopguard_v2.py      sha256 0d301d745d872c876ae788898083fbe47a717b090e210c73be00c56fbd82e932
  #   loopguard-v2.patch   sha256 792d1b95d4e7d0170482617098a86e13b7072cc77f618efc6388eeed5acdf340
  #   loopguard.patch      sha256 d55125c2aecff090974866daebac93e149fba1c5300e289db5271ebf86f68081
  # (loopguard.patch is v1, kept so a v1-guarded template can be stripped back
  # to stock on the way to v2.) Upstream ships no v2 template applier —
  # loopguard_v2.py is the rule's reference and apply_loopguard.py is v1-only
  # — so apply_loopguard_v2.py is local: the same anchor mechanism, the
  # official v2 hunks, plus the v1->v2 migration. fetch-model.sh runs it on
  # the pack's tokenizer template — the stock Qwen4 template iq_pack exported
  # from the GGUF — cutting a replayed thinking block back to where its loop
  # began, dropping the short lines that end the kept part and the filler an
  # earlier block already holds, so a looping block cannot seed the next one.
  loopguardDir = pkgs.runCommand "strata-loopguard" { }
    ''
      mkdir -p $out
      cp ${./apply_loopguard_v2.py} $out/apply_loopguard_v2.py
      cp ${./loopguard-v2.patch} $out/loopguard-v2.patch
      cp ${./loopguard.patch} $out/loopguard.patch
      cp ${./loopguard_v2.py} $out/loopguard_v2.py
    '';
  modelFetchScript =
    let
      header = ''
        export STRATA_MODEL_MANIFEST=${lib.escapeShellArg modelManifestJson}
        export STRATA_MODEL_TARGET="''${STRATA_MODEL_TARGET:-${stateDir}}"
        export STRATA_LOOPGUARD_DIR=${lib.escapeShellArg loopguardDir}
        export STRATA_ALIGN_TOOL=${./quasar-align.py}
      '';
    in
    pkgs.writeShellApplication {
      name = "strata-fetch-model";
      runtimeInputs = [
        (pkgs.callPackage ./prep-tools.nix { inherit strataSrc; })
        pkgs.llama-cpp
        pkgs.curl
        pkgs.jq
        pkgs.coreutils
        pkgs.diffutils
        pkgs.python3
      ];
      text = header + builtins.readFile ./fetch-model.sh;
    };
in
{
  options.custom.strata = {
    enable = lib.mkEnableOption "the Strata inference server";

    autoStart = lib.mkEnableOption "starting Strata at boot" // {
      description = lib.mdDoc ''
        Whether the service starts at boot. Off by default: the engine holds
        the GPU's expert cache for as long as it runs.
      '';
    };

    lazyLoad = lib.mkEnableOption ''
      starting the API with the model unloaded: the engine and the vision
      encoder start with the first request (the server's `lazy_load` config
      key; a CLI flag would reach the engine, which does not know it)
    '';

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
      default = pkgs.callPackage ./server.nix { inherit strataSrc; };
      defaultText = lib.literalExpression "pkgs.callPackage ./server.nix { }";
      description = lib.mdDoc "The Strata Terminal (`strata serve`); carries no engine of its own.";
    };

    engineVariant = lib.mkOption {
      type = lib.types.str;
      default = "strata";
      example = "NoTensorStrata";
      description = lib.mdDoc ''
        Which engine variant to build: a key of the module's `engines`
        attrset. The default is the upstream `strata` build; override (e.g.
        `NoTensorStrata`) to build a fork (see ./sources/flake.nix).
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
      default = pkgs.callPackage ./vision.nix { inherit strataSrc; };
      defaultText = lib.literalExpression "pkgs.callPackage ./vision.nix { }";
      description = lib.mdDoc "The CPU picture reader {option}`vision` runs.";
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
      description = lib.mdDoc "The model id the API reports.";
    };

    tokenizer = lib.mkOption {
      type = lib.types.str;
      example = "/var/lib/strata/packs/qwen4-35b-a3b-gsq-rco-iq3_xxs/tokenizer";
      description = lib.mdDoc "The pack's tokenizer directory.";
    };

    args = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--expert-cache"
        "auto"
      ];
      description = lib.mdDoc "Engine arguments (`strata --help`, or the run config of `strata launch`).";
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
        The model shape the server's engine-argument path picks. Set for the
        Qwen4-35B-A3B packs; leave unset for the rest.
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
        server. With `mtp`, the `--mtp` path and `--spec` belong in {option}`args`.
        With `dflash2` the server rewrites the engine arguments itself at every
        start (window, confidence and the block-input tap included) and reads the
        pack from the state directory's `dflash2/` — the folder it derives from
        {option}`args`' `--pack`; {option}`modelFetch` builds it from the pinned
        RadixArk weights when the manifest carries one. Keeping `--mtp` in
        `args` beside it leaves the MTP as the fallback when the pack is missing.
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
          the trunk view, the expert-index pack, the MTP runtime, the DFlash2
          drafter pack and the expert profile, and applies the chat-template
          loop guard to the pack's tokenizer template. Re-running is safe:
          anything that already verifies is skipped.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    custom.strata.engineSettings = engineSettings;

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
        ExecStart = lib.escapeShellArgs [
          (lib.getExe cfg.package)
          "serve"
          "--profile"
          engineConfig
        ];
        DynamicUser = true;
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
