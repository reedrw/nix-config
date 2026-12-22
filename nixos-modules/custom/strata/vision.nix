# strata-vision, Strata's picture reader. Since 0.2.16 it is Strata's own Qwen
# vision tower (tools/vision/own): no ggml, llama.cpp or mtmd inside, so it
# needs neither ROCm nor a second source pin, and it builds in minutes. The
# server starts it from the config's `vision` section, hands it each picture
# and gives the engine the embeddings it writes back.
#
# The CPU reader is what nixos-desktop runs: a GPU encoder would keep 1-1.4 GB
# of VRAM the expert cache uses, and the trial measured the CPU reader at a
# few seconds per picture in system RAM (~1 GB) instead.
#
# Takes the engine derivation instead of the source tree: the engine already
# pins the tree and reads its version from it, so the reader builds from the
# same tree as the engine it serves and the two cannot disagree.
{
  lib,
  stdenv,
  cmake,
  ninja,
  strataEngine,
}:

stdenv.mkDerivation {
  pname = "strata-vision";
  inherit (strataEngine) version src;
  # Whole-tree source: the reader's CMakeLists sits two levels down and reaches
  # engine/cmake/ relative to the tree.
  cmakeDir = "../terminal/tools/vision";

  nativeBuildInputs = [
    cmake
    ninja
  ];

  cmakeFlags = [
    (lib.cmakeBool "STRATA_PORTABLE" true)
    (lib.cmakeBool "STRATA_VISION_CUDA" false)
    (lib.cmakeBool "STRATA_VISION_HIP" false)
    (lib.cmakeBool "STRATA_VISION_METAL" false)
    (lib.cmakeBool "STRATA_VISION_ORACLES" false)
    (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
  ];
  ninjaFlags = [ "strata-vision" ];

  installPhase = ''
    install -Dm755 bin/strata-vision $out/bin/strata-vision
  '';

  meta = {
    description = "Strata's picture reader, which turns images into embeddings for the engine";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    mainProgram = "strata-vision";
    platforms = lib.platforms.linux;
  };
}
