# Strata's Terminal: the `strata` command, which sets up a model, serves it and
# watches it. The package shape against the pinned source (the selected engine
# variant's tree) and this repo's nixpkgs.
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
  strataSrc,
}:
let
  # The Terminal's version, read from the code so the package and
  # `strata --version` cannot disagree.
  version =
    let
      line = lib.findFirst (l: lib.hasPrefix "PRODUCT_VERSION" l) "PRODUCT_VERSION = \"0.0.0\""
        (lib.splitString "\n" (builtins.readFile "${strataSrc}/terminal/strata_cli/__init__.py"));
    in
    lib.head (builtins.match ''PRODUCT_VERSION = "([^"]*)"'' line);

  # What the Terminal and the API server import at run time: the pins of
  # terminal/requirements.txt plus what setup.py adds (textual for the launch
  # and monitor screens) and the optional-hop imports (jsonschema, truststore,
  # zstandard). nixpkgs' versions are the pins or newer.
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

  src = lib.cleanSourceWith {
    src = "${strataSrc}/terminal";
    filter =
      path: _type:
      !(lib.elem (baseNameOf path) [
        "__pycache__"
        "tests"
        ".pytest_cache"
        ".venv"
      ]);
  };

  # Local patches: the `terminal` theme (the default) paints the views with the
  # terminal's own ANSI palette instead of hardcoded hex pastels; the Qwen4
  # DFlash2 gate keeps HIP next to CUDA and SYCL (the fork's engine runs the
  # Qwen4 drafter on HIP, the upstream Terminal stopped offering it there).
  patches = [
    ./patches/ansi-theme.patch
    ./patches/dflash2-hip.patch
  ];

  nativeBuildInputs = [ makeWrapper ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    mkdir -p $out/share/strata
    cp -a . $out/share/strata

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
