# The compiler half of TheRock, split out so it caches on its own: this
# derivation builds only the amd-llvm sub-project (LLVM + clang + the device
# libs it carries) and installs its stage tree. default.nix imports it, drops
# the stage into the build tree with a .prebuilt marker, and builds the rest of
# the tree against it, so a change that does not touch the compiler inputs
# reuses this output instead of recompiling LLVM.
#
# The flags, search paths and clang config files mirror default.nix exactly;
# only the enabled components and the build target differ.
{
  lib,
  cmake,
  ninja,
  git,
  pkg-config,
  python,
  autoconf,
  automake,
  bison,
  flex,
  libtool,
  perl,
  texinfo,
  xxd,
  makeWrapper,
  gfortran13,
  hostCC,
  hostStdenv,
  src,
  clangCfg,
  envExports,
  buildInputs,
  searchPaths,
  amdgpuTarget,
  version,
}:
hostStdenv.mkDerivation {
  pname = "rocm-therock-compiler";
  inherit version src;

  nativeBuildInputs = [
    cmake
    ninja
    git
    pkg-config
    python
    autoconf
    automake
    bison
    flex
    libtool
    perl
    texinfo
    xxd
    hostCC
    gfortran13
    makeWrapper
  ];
  inherit buildInputs;
  inherit (searchPaths) CPATH LIBRARY_PATH LDFLAGS;

  hardeningDisable = [ "all" ];
  dontPatchELF = true;
  dontUpdateAutotoolsGnuConfigScripts = true;

  cmakeFlags = [
    "-GNinja"
    "-DTHEROCK_ENABLE_ALL=OFF"
    "-DTHEROCK_BUNDLE_SYSDEPS=OFF"
    "-DTHEROCK_AMDGPU_TARGETS=${amdgpuTarget}"
    "-DTHEROCK_DIST_AMDGPU_FAMILIES=dcgpu-all;dgpu-all;igpu-all"
    "-DTHEROCK_ENABLE_BASE=ON"
    "-DTHEROCK_ENABLE_COMPILER=ON"
    "-DLLVM_PARALLEL_LINK_JOBS=2"
    "-DFLANG_PARALLEL_COMPILE_JOBS=8"
    "-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON"
    "-Damd-llvm_CMAKE_ARGS=-DLLVM_EXTERNAL_SPIRV_HEADERS_SOURCE_DIR=${src}/third-party/spirv-headers"
  ];

  preConfigure =
    envExports
    + ''
      export CMAKE_BUILD_PARALLEL_LEVEL=$NIX_BUILD_CORES
    ''
    + clangCfg "$PWD/build/compiler/amd-llvm/build/bin"
    + clangCfg "$PWD/build/compiler/amd-llvm/stage/lib/llvm/bin";

  buildPhase = ''
    runHook preBuild
    cmake --build . --target amd-llvm --parallel "$NIX_BUILD_CORES"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    # The CMake hook leaves this phase in the build tree; TheRock installs each
    # sub-project's stage dir beside its build dir.
    mkdir -p $out
    cp -a compiler/amd-llvm/stage/. $out/
    runHook postInstall
  '';

  meta = {
    description = "TheRock 10.2 amd-llvm compiler stage for ${amdgpuTarget}";
    homepage = "https://github.com/ROCm/TheRock";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
}
