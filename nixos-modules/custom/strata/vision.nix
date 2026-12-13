# strata-vision, Strata's picture reader. Since 0.2.16 it is Strata's own Qwen
# vision tower (tools/vision/own): no ggml, llama.cpp or mtmd inside, so it
# needs neither ROCm nor a second source pin, and it builds in minutes. The
# server starts it from the config's `vision` section, hands it each picture
# and gives the engine the embeddings it writes back.
#
# The CPU reader is what nixos-desktop runs: a GPU encoder would keep 1-1.4 GB
# of VRAM the expert cache uses, and the trial measured the CPU reader at a
# few seconds per picture in system RAM (~1 GB) instead.
{
  lib,
  stdenv,
  cmake,
  ninja,
  strataSrc,
}:
let
  # The Terminal's version, read from the source so the package cannot
  # disagree with the CLI it ships beside.
  version =
    let
      line = lib.findFirst (l: lib.hasPrefix "PRODUCT_VERSION" l) "PRODUCT_VERSION = \"0.0.0\""
        (lib.splitString "\n" (builtins.readFile "${strataSrc}/terminal/strata_cli/__init__.py"));
    in
    builtins.elemAt (lib.splitString "\"" line) 1;
in
stdenv.mkDerivation {
  pname = "strata-vision";
  inherit version;
  src = strataSrc;
  # The source is the whole Strata tree (a directory store path): the cmake
  # hook runs in a build/ directory inside its root, and the reader's
  # CMakeLists.txt is two levels down, in terminal/tools/vision. Its
  # CMakeLists.txt reaches engine/cmake/ relative to the tree it is in, so
  # the whole tree has to be the source.
  cmakeDir = "../terminal/tools/vision";

  nativeBuildInputs = [
    cmake
    ninja
  ];

  cmakeFlags = [
    # The AVX2 release baseline, as Strata's release readers ship with.
    (lib.cmakeBool "STRATA_PORTABLE" true)
    (lib.cmakeBool "STRATA_VISION_CUDA" false)
    (lib.cmakeBool "STRATA_VISION_HIP" false)
    (lib.cmakeBool "STRATA_VISION_METAL" false)
    (lib.cmakeBool "STRATA_VISION_ORACLES" false)
    (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
  ];
  ninjaFlags = [ "strata-vision" ];

  installPhase = ''
    runHook preInstall
    install -Dm755 bin/strata-vision $out/bin/strata-vision
    runHook postInstall
  '';

  meta = {
    description = "Strata's picture reader, which turns images into embeddings for the engine";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    mainProgram = "strata-vision";
    platforms = lib.platforms.linux;
  };
}