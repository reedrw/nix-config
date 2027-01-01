# Strata's Terminal: the `strata` command, which sets up a model, serves it and
# watches it. Also the model preparation tools the fetch service runs
# (strata-qwen4-split, strata-iq-pack, strata-dflash2-pack, and the MTP-runtime
# and expert-profile writers): wrappers over the scripts in terminal/tools/. The
# tools are plain Python over numpy and Strata's own GGUF reader, so they need
# no vendored gguf-py beside the installed tree.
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
in
stdenv.mkDerivation {
  pname = "strata";
  inherit version;
  src = source;
  # The tree is the whole Strata source; patches and the build live in terminal/.
  sourceRoot = "source/terminal";

  # Local patches: the `terminal` theme (the default) paints the views with the
  # terminal's own ANSI palette instead of hardcoded hex pastels.
  patches = [
    ../patches/strata/ansi-theme.patch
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

    # The preparation tools the model fetch runs: each wraps a script in
    # terminal/tools/. Upstream and the RDNA fork carry different names for the
    # MTP runtime and the expert profile writer; wrap whichever the tree has, so
    # the package is correct against either source.
    wrap_tool() {
      [ -f "tools/$2" ] || return 0
      makeWrapper ${lib.getExe python} $out/bin/$1 --add-flags "$out/share/strata/tools/$2"
    }
    wrap_tool strata-qwen4-split qwen4_split_gguf.py
    wrap_tool strata-iq-pack iq_pack.py
    wrap_tool strata-dflash2-pack dflash2_pack.py
    wrap_tool strata-mtp-qwen4-rt mtp_qwen4_rt.py
    wrap_tool strata-qwen4-mtp-rt qwen4_mtp_rt.py
    wrap_tool strata-make-profile make_profile.py
    wrap_tool strata-nemochonk-tokenizer nemochonk_tokenizer.py

    # The upstream profile writer is not a shipped tool; it is the deterministic
    # uniform profile `strata launch` generates for the Qwen4 packs (the fork
    # replaced it with tools/make_profile.py). It needs the Terminal folder on
    # the path to import strata_control.qwen4_family.
    if [ -f strata_control/qwen4_family.py ]; then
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
    fi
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
