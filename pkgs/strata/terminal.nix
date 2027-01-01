# Strata's Terminal: the `strata` command, which sets up a model, serves it and
# watches it. Also the model preparation tools the fetch service runs
# (strata-qwen4-split, strata-iq-pack, strata-qwen4-mtp-rt, strata-dflash2-pack,
# strata-write-profile): wrappers over the scripts in terminal/tools/.
#
# The service runs `strata serve --profile <config.json>`; the engine and the
# picture reader come from the generated config, so this package carries no
# GPU code of its own. TEXTUAL_COLOR_SYSTEM defaults to "standard" so the
# monitor's terminal theme emits ANSI SGR codes the terminal's own palette
# paints; set it in the environment to override.
{
  lib,
  stdenv,
  makeWrapper,
  python3,
  zlib,
  source,
}:
let
  version = "0.2.41";

  # What the Terminal and the API server import at run time: the pins of
  # terminal/requirements.txt plus what setup.py adds (textual for the launch
  # and monitor screens) and the optional-hop imports (jsonschema, truststore,
  # zstandard). nixpkgs' versions are the pins or newer. numpy and regex are
  # for the preparation tools.
  python = python3.withPackages (ps: with ps; [
    certifi
    jinja2
    jsonschema
    numpy
    pillow
    psutil
    pyyaml
    regex
    requests
    rich
    textual
    truststore
    tqdm
    zstandard
  ]);

  # The preparation tools the model fetch runs: each wraps a script in
  # terminal/tools/ (plain Python over the Strata source, needing numpy and
  # regex).
  prepTools = [
    { name = "strata-qwen4-split"; script = "qwen4_split_gguf.py"; }
    { name = "strata-iq-pack"; script = "iq_pack.py"; }
    { name = "strata-qwen4-mtp-rt"; script = "qwen4_mtp_rt.py"; }
    { name = "strata-dflash2-pack"; script = "dflash2_pack.py"; }
  ];
in
stdenv.mkDerivation {
  pname = "strata";
  inherit version;
  src = source;
  # The tree is the whole Strata source; patches and the build live in terminal/.
  sourceRoot = "source/terminal";

  # Local patches: the `terminal` theme (the default) paints the views with the
  # terminal's own ANSI palette instead of hardcoded hex pastels; the Qwen4
  # DFlash2 gate keeps HIP next to CUDA and SYCL (the fork's engine runs the
  # Qwen4 drafter on HIP, the upstream Terminal stopped offering it there).
  patches = [
    ../patches/strata/ansi-theme.patch
    ../patches/strata/dflash2-hip.patch
  ];

  nativeBuildInputs = [ makeWrapper ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    mkdir -p $out/share/strata
    cp -a . $out/share/strata
    rm -rf $out/share/strata/{tests,__pycache__,.pytest_cache,.venv}

    # `python/` and `VERSION` are the markers cli.py uses to treat this folder
    # as a Terminal bundle, so installs go to the per-user folder instead of the
    # read-only store folder.
    ln -s ${python} $out/share/strata/python
    echo "${version}" > $out/share/strata/VERSION

    # The generated zsh completion as a site-functions file: the `#compdef`
    # header registers the command, the snippet's `compinit` line is dropped
    # (this runs mid-completion), and the tail covers the first TAB.
    mkdir -p $out/share/zsh/site-functions
    local completion=$out/share/zsh/site-functions/_strata
    echo '#compdef strata' > "$completion"
    (cd $out/share/strata && ./python/bin/python strata.py complete --shell zsh) \
      | sed '/^autoload -U +X compinit/d' >> "$completion"
    cat >> "$completion" <<'STRATA-ZSH-TAIL'
    if [ -z "''${COMP_WORDS:-}" ]; then
      _bash_complete -F _strata
    fi
    STRATA-ZSH-TAIL

    ${lib.concatMapStringsSep "\n" (t: ''
      makeWrapper ${lib.getExe python} $out/bin/${t.name} \
        --add-flags "$out/share/strata/tools/${t.script}"
    '') prepTools}

    # The profile writer is not a shipped tool; it is the deterministic uniform
    # profile `strata launch` generates for the Qwen4 packs. It needs the
    # Terminal folder on the path to import strata_control.qwen4_family.
    mkdir -p $out/lib
    cat > $out/lib/strata-write-profile.py <<PYEOF
    import sys

    sys.path.insert(0, "$out/share/strata")

    from strata_control.qwen4_family import write_uniform_profile

    if len(sys.argv) != 4:
        sys.exit("usage: strata-write-profile <out> <layers> <experts>")

    write_uniform_profile(sys.argv[1], int(sys.argv[2]), int(sys.argv[3]))
    PYEOF

    makeWrapper ${lib.getExe python} $out/bin/strata-write-profile \
      --add-flags "$out/lib/strata-write-profile.py"
  '';

  postFixup = ''
    makeWrapper ${lib.getExe python} $out/bin/strata \
      --add-flags "$out/share/strata/strata.py" \
      --run 'export TEXTUAL_COLOR_SYSTEM="''${TEXTUAL_COLOR_SYSTEM:-standard}"' \
      --suffix LD_LIBRARY_PATH : "/run/opengl-driver/lib:/run/opengl-driver-32/lib:${
        lib.makeLibraryPath [
          stdenv.cc.cc.lib
          zlib
        ]
      }"
  '';

  meta = {
    description = "Run Qwen3.8-Flash-Next and Qwen4-35B-A3B locally, with an OpenAI- and Anthropic-compatible API";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    mainProgram = "strata";
    platforms = lib.platforms.unix;
  };
}
