# Strata's Terminal: the `strata` command, which sets up a model, serves it and
# watches it. This is the upstream flake's package shape (a clean copy of
# terminal/, a Python with the run-time packages, a wrapper that points the CLI
# at strata.py), against the pinned source and this repo's nixpkgs.
#
# The service runs `strata serve --profile <config.json>` — the foreground form
# of the server. The engine and the picture reader come from the config the
# module generates, so this package carries no GPU code of its own; the
# LD_LIBRARY_PATH the wrapper adds exists for engines downloaded as prebuilt
# programs (which need the driver's libcuda), and is inert for the Nix-built
# engine this module uses. TEXTUAL_COLOR_SYSTEM defaults to "standard" so the
# monitor's terminal theme emits ANSI SGR codes the terminal's own palette
# paints; set it in the environment to override (e.g. truecolor for the hex
# dark/light themes).
{
  lib,
  stdenv,
  makeWrapper,
  patch,
  python3,
  zlib,
  strataSrc,
}:
let
  # The version is read from the code, so the package and `strata --version`
  # cannot disagree.
  version =
    let
      line = lib.findFirst (l: lib.hasPrefix "PRODUCT_VERSION" l) "PRODUCT_VERSION = \"0.0.0\""
        (lib.splitString "\n" (builtins.readFile "${strataSrc}/terminal/strata_cli/__init__.py"));
    in
    builtins.elemAt (lib.splitString "\"" line) 1;

  # What the Terminal and the API server import at run time: the pins of
  # terminal/requirements.txt plus what setup.py adds (textual for the launch
  # and monitor screens) and the optional-hop imports (jsonschema, truststore,
  # zstandard). nixpkgs' versions are the pins or newer.
  runtimePackages = ps: with ps; [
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
  ];
  python = python3.withPackages runtimePackages;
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

  nativeBuildInputs = [ makeWrapper patch ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    # Local patch: the `terminal` theme (the default) paints the views with the
    # terminal's own ANSI palette instead of hardcoded hex pastels.
    patch -p1 < ${./ansi-theme.patch}
    mkdir -p $out/share/strata
    cp -a . $out/share/strata
    # The released Terminal carries a private interpreter in `python/` and a
    # VERSION file; strata_cli/cli.py looks for exactly those two to know that
    # its own folder is not writable and that an install goes to the per-user
    # folder. The store is not writable in the same way.
    ln -s ${python} $out/share/strata/python
    echo "${version}" > $out/share/strata/VERSION
    # The zsh completion from `strata complete --shell zsh`, as a
    # site-functions file. Three edits to the generated snippet: the
    # `#compdef strata` header, which compinit's scan requires to register
    # the command at all; dropping the snippet's `compinit` line, since this
    # file runs mid-completion as the autoloaded _strata; and a tail that
    # completes the first TAB, before the compdef registration exists.
    mkdir -p $out/share/zsh/site-functions
    {
      echo '#compdef strata'
      (cd $out/share/strata && ./python/bin/python strata.py complete --shell zsh) \
        | sed -e '/^autoload -U +X compinit/d'
      cat <<'STRATA-ZSH-TAIL'
if [ -z "''${COMP_WORDS:-}" ]; then
  _bash_complete -F _strata
fi
STRATA-ZSH-TAIL
    } > $out/share/zsh/site-functions/_strata
    runHook postInstall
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