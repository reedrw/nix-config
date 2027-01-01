# Strata's engine: the C++/HIP inference binary, compiled from the pinned
# Strata tree (source.nix: upstream by default) for one AMD GPU target — the
# NixOS shape of the prebuilt download, linked against ROCm (nixpkgs' by
# default), so the whole stack lives in the store and survives garbage
# collection. A host on other hardware overrides `src`/`version` with its own
# fork (nixos-desktop pins NoTensorStrata for its RDNA2 card).
#
# `gpuTargets` defaults to gfx1030, the RDNA2 card nixos-desktop runs; other
# cards override it. The RDNA fork names the q4_lite build's binary
# strata-qwen4 and leaves a `strata` compat symlink beside it; upstream names
# it `strata` directly — the install below takes `strata` either way.
#
# STRATA_GEOMETRY names the model shape the kernels are compiled for; the
# Qwen4-35B-A3B IQ3/Q4 packs run on the q4_lite shape the trial measured.
{
  lib,
  stdenv,
  cmake,
  ninja,
  zlib,
  autoPatchelfHook,
  source,
  rocmPackages,
  gpuTargets ? [ "gfx1030" ],
  geometry ? "q4_lite",
  portable ? true,
  extraCmakeFlags ? [ ],
}:
stdenv.mkDerivation {
  pname = "strata-engine";
  version = "0.1.93";
  src = source;
  # The source is the whole Strata tree (a directory store path): the cmake
  # hook runs in a build/ directory inside its root, so the engine's
  # CMakeLists.txt is one level up, in engine/.
  cmakeDir = "../engine";

  nativeBuildInputs = [
    cmake
    ninja
    # A foreign ROCm's clang does not link for Nix; autoPatchelf sets the
    # interpreter and the buildInputs' library paths.
    autoPatchelfHook
  ];
  buildInputs =
    (with rocmPackages; [
      clr
      hipblas
      hipblas-common
      hipblaslt
      rocblas
      rocprim
      hipcub
      rocm-device-libs
    ])
    ++ [
      zlib
      # The engine is compiled against stdenv's libstdc++ (GCC 16 here); a ROCm
      # prefix built with an older GCC drags its own libstdc++ onto the RPATH,
      # which is too old for the symbols the engine needs. Put the host's first.
      stdenv.cc.cc.lib
    ];

  cmakeFlags = [
    (lib.cmakeBool "STRATA_ENABLE_HIP" true)
    (lib.cmakeBool "STRATA_ENABLE_CUDA" false)
    (lib.cmakeBool "STRATA_ENABLE_SYCL" false)
    # The AVX2 release baseline, as Strata's release builds ship: no
    # -march=native, the output runs on any AVX2 PC. Forks that build native
    # (their own recipe) pass portable = false.
    (lib.cmakeBool "STRATA_PORTABLE" portable)
    (lib.cmakeBool "STRATA_BUILD_TESTS" false)
    # The fork binds HIP binaries hermetically to a pinned TheRock tree by
    # default; under nix the store path is the hermeticity (autoPatchelfHook
    # writes the run paths), and the binding's link-time --no-default-config
    # would drop the clang cfg that locates the GCC prefix. Off by default;
    # a host that wants the bundle layout re-enables it.
    (lib.cmakeBool "STRATA_HERMETIC_ROCM" false)
    (lib.cmakeFeature "STRATA_GEOMETRY" geometry)
    (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
    (lib.cmakeFeature "CMAKE_HIP_ARCHITECTURES" (lib.concatStringsSep ";" gpuTargets))
    # The HIP compiler comes from rocmPackages' clr (nixpkgs' ROCm by default).
    (lib.cmakeFeature "CMAKE_HIP_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
    # The fork's tree force-includes the HIP bf16 shim into every C++ TU, and
    # the shim's headers need clang's __builtin_elementwise_* — so C and C++
    # come from the same ROCm clang as the HIP compiler (the fork's own build
    # does the same).
    (lib.cmakeFeature "CMAKE_C_COMPILER" "${rocmPackages.clr.hipClangPath}/clang")
    (lib.cmakeFeature "CMAKE_CXX_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
  ] ++ extraCmakeFlags;
  ninjaFlags = [ "strata" ];

  installPhase = ''
    install -Dm755 strata $out/bin/strata
  '';

  meta = {
    description = "Strata's inference engine (HIP build for one AMD GPU target)";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    mainProgram = "strata";
    platforms = [ "x86_64-linux" ];
  };
}