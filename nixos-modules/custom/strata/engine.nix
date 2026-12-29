# Strata's engine: the C++/HIP inference binary, compiled from Strata's source
# for one AMD GPU target — the NixOS shape of the prebuilt download, linked
# against nixpkgs' ROCm, so the whole stack lives in the store and survives
# garbage collection.
#
# ## Why gfx1030
#
# The card nixos-desktop runs (RX 6800/6900-class RDNA2). Other cards need
# their own target (Strata's docs/AMD_HIP.md) or a gpuTargets override.
#
# ## Why q4_lite geometry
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
  rocmPackages,
  strataSrc,
  gpuTargets ? [ "gfx1030" ],
  geometry ? "q4_lite",
  portable ? true,
  extraCmakeFlags ? [ ],
}:
let
  # The engine's own version, read from the source so the package and the
  # binary cannot disagree. The stack's GPU-side packages (the engine itself,
  # the vision reader, the prep tools) take theirs from this derivation; the
  # Terminal derives its own from the Terminal source.
  version =
    let
      line = lib.findFirst (l: lib.hasPrefix "project(strata VERSION" l) "project(strata VERSION 0.0.0"
        (lib.splitString "\n" (builtins.readFile "${strataSrc}/engine/CMakeLists.txt"));
    in
    lib.head (builtins.match ''project\(strata VERSION ([^ ]*).*'' line);
in
stdenv.mkDerivation {
  pname = "strata-engine";
  inherit version;
  src = strataSrc;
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
    ++ [ zlib ];

  cmakeFlags = [
    (lib.cmakeBool "STRATA_ENABLE_HIP" true)
    (lib.cmakeBool "STRATA_ENABLE_CUDA" false)
    (lib.cmakeBool "STRATA_ENABLE_SYCL" false)
    # The AVX2 release baseline, as Strata's release builds ship: no
    # -march=native, the output runs on any AVX2 PC. Forks that build native
    # (their own recipe) pass portable = false.
    (lib.cmakeBool "STRATA_PORTABLE" portable)
    (lib.cmakeBool "STRATA_BUILD_TESTS" false)
    (lib.cmakeFeature "STRATA_GEOMETRY" geometry)
    (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
    (lib.cmakeFeature "CMAKE_HIP_ARCHITECTURES" (lib.concatStringsSep ";" gpuTargets))
    # The HIP compiler comes from nixpkgs' ROCm (the same clr clang the trial's
    # engine build used); the host compiler stays stdenv's.
    (lib.cmakeFeature "CMAKE_HIP_COMPILER" "${rocmPackages.clr.hipClangPath}/clang++")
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