# The NemoChonk engine: the fork's standalone HIP build of the NemoChonk-Nano
# 95B-A7B runtime (engine/src/nemochonk/hip, target `nemochonk`, shipped as
# strata-nemochonk). It serves the .strata packs (Ultra trunk + DMTP-5 drafter +
# Vision shard) behind the same --serve line protocol as the Qwen engines, with
# the vision encoder in-process (no separate picture reader).
#
# Built against the same ROCm as the Qwen engine (rocmPackages, one TheRock
# prefix): STRATA_HERMETIC_ROCM off — the store path is the hermeticity, and
# autoPatchelfHook writes the run paths. gpuTargets defaults to gfx1030, the
# card nixos-desktop runs.
{
  lib,
  stdenv,
  cmake,
  ninja,
  autoPatchelfHook,
  source,
  rocmPackages,
  gpuTargets ? [ "gfx1030" ],
}:
stdenv.mkDerivation {
  pname = "strata-engine-nemochonk";
  # The fork reads its engine version from engine/CMakeLists.txt's project().
  version = "0.1.70";
  src = source;
  patches = [
    ../patches/strata/nemochonk-pf-cpu.patch
    ../patches/strata/nemochonk-dsa-r2-prefill.patch
  ];
  # The standalone build's CMakeLists sits three levels down and reaches the
  # engine's include/ and the models/nemochonk runtime beside it.
  cmakeDir = "../engine/src/nemochonk/hip";

  nativeBuildInputs = [
    cmake
    ninja
    autoPatchelfHook
  ];
  buildInputs =
    (with rocmPackages; [
      clr
      hipblas
      rocblas
    ])
    ++ [
      # As the Qwen engine: a ROCm prefix built with an older GCC drags its own
      # libstdc++ onto the RPATH; the host's goes first.
      stdenv.cc.cc.lib
    ];

  cmakeFlags = [
    (lib.cmakeBool "STRATA_HERMETIC_ROCM" false)
    (lib.cmakeFeature "NC_HIP_ARCH" (lib.concatStringsSep ";" gpuTargets))
    (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
    # As the Qwen engine: the fork's tree force-includes the HIP bf16 shim into
    # every C++ TU, and the shim's headers need clang's __builtin_elementwise_*
    # — so C and C++ come from the same ROCm clang as the HIP compiler (the
    # fork's own build does the same).
    (lib.cmakeFeature "CMAKE_HIP_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
    (lib.cmakeFeature "CMAKE_C_COMPILER" "${rocmPackages.clr.hipClangPath}/clang")
    (lib.cmakeFeature "CMAKE_CXX_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
  ];
  ninjaFlags = [ "nemochonk" ];

  installPhase = ''
    install -Dm755 strata-nemochonk $out/bin/strata-nemochonk
  '';

  meta = {
    description = "The NemoChonk-Nano 95B-A7B engine (standalone HIP build for one AMD GPU target)";
    homepage = "https://github.com/fgroo/NoTensorStrata";
    license = lib.licenses.mit;
    mainProgram = "strata-nemochonk";
    platforms = [ "x86_64-linux" ];
  };
}
