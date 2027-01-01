# TheRock 10.2 (https://github.com/ROCm/TheRock, tag therock-10.2): ROCm built
# from source — the same sources and settings TheRock's own release build
# uses, with the components the engine links against enabled: the compiler
# toolchain (amd-llvm, device-libs, hipify), the core runtime (ROCR-Runtime,
# rocminfo), the HIP runtime (clr, hip), kpack, amdsmi and the BLAS/PRIM
# libraries (rocBLAS, hipBLAS, hipBLASLt, rocPRIM, hipCUB) for one AMD GPU
# target. One prefix stands in for every ROCm component, as the wheel SDK did.
#
# Built against nixpkgs' libraries rather than TheRock's bundled sysdeps
# (THEROCK_BUNDLE_SYSDEPS=OFF), so nothing in the tree needs patchelf: the
# libraries link with run paths from LDFLAGS, and the bundled-sysdeps rewrite
# step never runs. The host compiler is GCC 13, the release of TheRock's CI
# image: HIP's host_defines.h defines `__noinline__` as nothing for a C++
# compile, and the <format> of later GCCs writes `[[__gnu__::__noinline__]]`,
# which then does not parse.
#
# The build is offline: the third-party tarballs TheRock downloads from its
# S3 mirror are fetched here and their URLs rewritten to the store, and
# Tensile's pip install runs against the build Python's packages with the
# index and build isolation off.
{
  lib,
  stdenv,
  stdenvAdapters,
  fetchgit,
  fetchurl,
  runCommand,
  patch,
  symlinkJoin,
  python3,
  zstd,
  gcc13,
  gfortran13,
  glibc,
  cmake,
  ninja,
  git,
  pkg-config,
  autoconf,
  automake,
  bison,
  flex,
  libtool,
  perl,
  texinfo,
  xxd,
  makeWrapper,
  zlib,
  libdrm,
  libnl,
  libmnl,
  libGL,
  libX11,
  xorgproto,
  numactl,
  elfutils,
  sqlite,
  amdgpuTarget ? "gfx1030",
}:
let
  lock = lib.importJSON ./sources.json;
  version = "10.2.0";

  entryAt =
    path: lib.findFirst (e: e.path == path) (throw "rocm-therock: no source entry at '${path}'") lock;
  # An entry may carry a name: the fetchgit output path is name-derived, and
  # a changed entry (say, one gaining submodules) must not collide with the
  # output its predecessor already filled.
  fetch =
    e:
    fetchgit (
      { inherit (e) url rev hash; fetchSubmodules = e.submodules or false; }
      // lib.optionalAttrs (e ? name) { inherit (e) name; }
    );

  # The host compiler: GCC 13, wrapped as nixpkgs wraps its own, so the
  # binaries it builds name the store's dynamic loader.
  gcc = gcc13.cc;
  hostCC = stdenv.cc.override { cc = gcc; };
  hostStdenv = stdenvAdapters.overrideCC stdenv hostCC;

  # The GCC prefix clang's config files name with --gcc-toolchain: the glibc
  # and GCC headers, startup files and libstdc++ in the layout clang looks
  # for. The clang TheRock builds has no Nix wrapper, so without it clang
  # finds neither the C library nor libstdc++.
  triple = stdenv.hostPlatform.config;
  gccHeaders = symlinkJoin {
    name = "rocm-therock-gcc-headers";
    paths = [
      glibc.dev
      gcc
    ];
    postBuild = ''
      rm -rf $out/{bin,libexec,nix-support,lib64,share,etc}
      rm -f $out/lib/gcc/${triple}/*/plugin/include/auto-host.h
      mkdir $TMPDIR/headers
      mv $out/* $TMPDIR/headers
      cp -Lr --no-preserve=mode $TMPDIR/headers/* $out/
      versioned="$(echo $out/include/c++/*/)"
      mv "$versioned"/* $out/include/c++/
      rm -rf "$versioned"
    '';
  };
  gccPrefix = symlinkJoin {
    name = "rocm-therock-gcc-prefix";
    paths = [
      gccHeaders
      glibc
      (lib.getLib gcc)
    ];
    postBuild = ''
      rm -rf $out/{bin,libexec,nix-support,lib64,share,etc}
      rm -f $out/lib/ld-linux-x86-64.so.2
      ln -s $out $out/${triple}
      # nixpkgs' glibc ships no 32-bit stubs header, so a -m32 compile dies on
      # gnu/stubs-32.h; compiler-rt's i386 builtins need it. Empty: i386 has
      # no unimplemented syscall worth stubbing here.
      mkdir -p $out/include/gnu
      cat > $out/include/gnu/stubs-32.h <<EOF
      /* Empty: see nixpkgs glibc lacking gnu/stubs-32.h. */
      EOF
    '';
  };
  # The library directories the programs clang links load from at run time.
  runtimeLibDirs = [
    "${lib.getLib glibc}/lib"
    "${lib.getLib gcc}/lib"
  ];

  # The Python environment of TheRock's build tools, and the one Tensile's
  # virtualenv sees through --system-site-packages: its requirements plus the
  # setuptools and wheel pip builds with, so the index stays off.
  python = python3.withPackages (
    p: with p; [
      pyyaml
      jinja2
      packaging
      setuptools
      wheel
      msgpack
      joblib
      rich
      cppheaderparser
      zstandard
    ]
  );

  # The third-party tarballs TheRock downloads from its S3 mirror at build
  # time; the source assembly rewrites their URLs to these store paths.
  thirdParty = {
    fmt = {
      file = "fmt-11.1.3.zip";
      dir = "third-party/fmt";
      hash = "7df2fd3426b18d552840c071c977dc891efe274051d2e7c47e2c83c3918ba6df";
    };
    yaml-cpp = {
      file = "yaml-cpp-0.8.0.tar.gz";
      dir = "third-party/yaml-cpp";
      hash = "fbe74bbdcee21d656715688706da3c8becfd946d92cd44705cc6098bb23b3a16";
    };
    spdlog = {
      file = "spdlog-1.15.3.tar.gz";
      dir = "third-party/spdlog";
      hash = "15a04e69c222eb6c01094b5c7ff8a249b36bb22788d72519646fb85feb267e67";
    };
    msgpack-cxx = {
      file = "msgpack-cxx-7.0.0.tar.gz";
      dir = "third-party/msgpack-cxx";
      hash = "7504b7af7e7b9002ce529d4f941e1b7fb1fb435768780ce7da4abaac79bb156f";
    };
    libdivide = {
      file = "libdivide-5.2.0.tar.gz";
      dir = "third-party/libdivide";
      hash = "73ae910c4cdbda823b7df2c1e0e1e7427464ebc43fc770b1a30bb598cb703f49";
    };
    catch2 = {
      file = "Catch2-3.8.1.tar.gz";
      dir = "third-party/Catch2";
      hash = "18b3f70ac80fccc340d8c6ff0f339b2ae64944782f8d2fca2bd705cf47cadb79";
    };
    googletest = {
      file = "googletest-1.17.0.tar.gz";
      dir = "third-party/googletest";
      hash = "65fab701d9829d38cb77c14acdc431d2108bfdbf8979e40eb8ae567edf10b27c";
    };
    openblas = {
      file = "OpenBLAS-18638c7.tar.gz";
      dir = "third-party/host-blas";
      hash = "5d81882fdf45a92a190bda2be2922d3372fef19af8f4442f720c0ebc4d10eba8";
    };
    elfio = {
      file = "elfio-3.12.tar.gz";
      dir = "third-party/elfio";
      hash = "caf49f3bf55a9c99c98ebea4b05c79281875783802e892729eea0415505f68c4";
    };
    simde = {
      file = "simde-0.8.2.tar.gz";
      dir = "third-party/simde";
      hash = "ed2a3268658f2f2a9b5367628a85ccd4cf9516460ed8604eed369653d49b25fb";
    };
    eigen = {
      file = "eigen-3.4.0.tar.bz2";
      dir = "third-party/eigen";
      hash = "b4c198460eba6f28d34894e3a5710998818515104d6e74e5cc331ce31e46e626";
    };
    fftw3 = {
      file = "fftw-3.3.10.tar.gz";
      dir = "third-party/fftw3";
      hash = "56c932549852cddcfafdab3820b0200c7742675be92179e59e6215b340e26467";
    };
    flatbuffers = {
      file = "flatbuffers-25.9.23.tar.gz";
      dir = "third-party/flatbuffers";
      hash = "9102253214dea6ae10c2ac966ea1ed2155d22202390b532d1dea64935c518ada";
    };
    functionalplus = {
      file = "FunctionalPlus-0.2.25.tar.gz";
      dir = "third-party/FunctionalPlus";
      hash = "9b5e24bbc92f43b977dc83efbc173bcf07dbe07f8718fc2670093655b56fcee3";
    };
    nlohmann-json = {
      file = "json-3.12.0.tar.gz";
      dir = "third-party/nlohmann-json";
      hash = "42f6e95cad6ec532fd372391373363b62a14af6d771056dbfc86160e6dfff7aa";
    };
    frugally-deep = {
      file = "frugally-deep-0.15.31.tar.gz";
      dir = "third-party/frugally-deep";
      hash = "49bf5e30ad2d33e464433afbc8b6fe8536fc959474004a1ce2ac03d7c54bc8ba";
    };
    suitesparse = {
      file = "SuiteSparse-7.8.3.tar.gz";
      dir = "third-party/SuiteSparse";
      hash = "ce39b28d4038a09c14f21e02c664401be73c0cb96a9198418d6a98a7db73a259";
    };
    otf2 = {
      file = "otf2-3.0.3.tar.gz";
      dir = "rocm-systems/projects/rocprofiler-sdk/external/otf2";
      hash = "18a3905f7917340387e3edc8e5766f31ab1af41f4ecc5665da6c769ca21c4ee8";
    };
  };
  thirdPartyFetch = name: fetchurl {
    url = "https://rocm-third-party-deps.s3.us-east-2.amazonaws.com/${thirdParty.${name}.file}";
    sha256 = thirdParty.${name}.hash;
  };

  # A zstd CMake config over nixpkgs' zstd, named as TheRock's sysdeps name
  # it: kpack and msgpack-cxx ask for zstd::libzstd, which nixpkgs does not
  # ship a config for.
  zstdCmake = runCommand "rocm-therock-zstd-cmake" { } ''
    mkdir -p $out/lib/cmake/zstd
    cat > $out/lib/cmake/zstd/zstd-config.cmake <<EOF
    if(NOT TARGET zstd::libzstd)
      add_library(zstd::libzstd SHARED IMPORTED)
      set_target_properties(zstd::libzstd PROPERTIES
        IMPORTED_LOCATION "${lib.getLib zstd}/lib/libzstd.so"
        INTERFACE_INCLUDE_DIRECTORIES "${zstd.dev}/include")
    endif()
    if(NOT TARGET zstd::libzstd_static)
      add_library(zstd::libzstd_static STATIC IMPORTED)
      set_target_properties(zstd::libzstd_static PROPERTIES
        IMPORTED_LOCATION "${lib.getLib zstd}/lib/libzstd.so"
        INTERFACE_INCLUDE_DIRECTORIES "${zstd.dev}/include")
    endif()
    EOF
  '';

  # The source tree TheRock builds: the locked commit with the submodules of
  # the build checked out at their paths, the two repairs of this tree
  # applied, the third-party URLs rewritten to the store, and the interpreter
  # lines of the scripts rewritten for the sandbox.
  src = runCommand "rocm-therock-src-${version}" {
    nativeBuildInputs = [ patch ];
  } (
    let
      root = entryAt "therock";
      nested = lib.filter (e: e.path != "therock") lock;
    in
    ''
      cp -r ${fetch root} $out
      chmod -R u+w $out
      ${lib.concatMapStrings (
        e:
        ''
          rm -rf "$out/${e.path}"
          mkdir -p "$(dirname "$out/${e.path}")"
          cp -r ${fetch e} "$out/${e.path}"
          chmod -R u+w "$out/${e.path}"
        ''
      ) nested}
      patch -d $out -p1 --no-backup-if-mismatch -i ${../patches/rocm-therock/libcap-bash.patch}
      patch -d $out -p1 --no-backup-if-mismatch -i ${../patches/rocm-therock/opencl-os-release.patch}
      patch -d $out -p1 --no-backup-if-mismatch -i ${../patches/rocm-therock/forward-build-with-install-rpath.patch}
      patch -d $out -p1 --no-backup-if-mismatch -i ${../patches/rocm-therock/primlibs-benchmark-deps.patch}
      patch -d $out -p1 --no-backup-if-mismatch -i ${../patches/rocm-therock/nanobind-source.patch}
      patch -d $out -p1 --no-backup-if-mismatch -i ${../patches/rocm-therock/tensile-no-build-isolation.patch}
      ${lib.concatMapStrings (
        name:
        let
          t = thirdParty.${name};
        in
        ''
          sed -i 's|https://rocm-third-party-deps.s3.us-east-2.amazonaws.com/[^"]*|file://${thirdPartyFetch name}|g' "$out/${t.dir}/CMakeLists.txt"
        ''
      ) (lib.attrNames thirdParty)}
      patchShebangs --build $out
    ''
  );

  # The libraries the build links against: the compiler needs zlib, the SMI
  # library libdrm through pkg-config, the sysdeps libnl/libmnl, and the HIP
  # runtime libX11 and GL headers. Their headers go on CPATH, their libraries
  # on LIBRARY_PATH and the run path, as the compilers of TheRock's
  # sub-builds read them from the environment rather than from Nix's
  # cc-wrapper.
  buildInputs = [
    zlib
    libdrm
    libnl
    libmnl
    libGL
    libX11
    xorgproto
    numactl
    elfutils
    sqlite
    (lib.getLib gfortran13.cc)
  ];
  searchPaths = {
    # libnl's headers live under include/libnl3, so `netlink/...` includes
    # resolve; the generic dev-include path above does not reach them.
    CPATH =
      lib.makeSearchPathOutput "dev" "include" buildInputs
      + ":" + "${lib.getDev libnl}/include/libnl3";
    LIBRARY_PATH = lib.makeLibraryPath buildInputs;
    LDFLAGS = lib.concatMapStringsSep " " (dir: "-Wl,-rpath,${dir}") (
      lib.splitString ":" (lib.makeLibraryPath buildInputs)
    );
  };
  cmakePrefixPath = lib.concatStringsSep ":" (
    [ zstdCmake ]
    ++ lib.flatten [
      (map (p: p.dev or p) buildInputs)
      (map (p: p.lib or p) buildInputs)
    ]
  );

  # The clang config files: beside the clang TheRock builds, named for each
  # target, they give it the GCC prefix, the store's dynamic loader and run
  # paths, so the installed clang works without a wrapper. clang and clang++
  # also search the glibc headers of the prefix last, for every target, as
  # /usr/include is on a distribution; the per-driver files carry that flag,
  # since flang reads <triple>.cfg and does not take -idirafter.
  clangCfg =
    dir:
    let
      triples = [
        "${triple}"
        "i386-unknown-linux-gnu"
        "i686-unknown-linux-gnu"
      ];
      base =
        ''--gcc-toolchain=${gccPrefix}
          -Wl,--dynamic-linker=${stdenv.cc.bintools.dynamicLinker}''
        + lib.concatMapStringsSep "\n" (d: "\n-Wl,-rpath,${d}") (
          runtimeLibDirs ++ lib.splitString ":" (lib.makeLibraryPath buildInputs)
        );
      # clang's --gcc-toolchain only adds the GCC install's include dir when a
      # multilib matches the target; a -m32 compile of the x86_64 triple finds
      # no 32-bit dir and loses the headers. Add the prefix's include dir to
      # every cfg so the glibc headers are always reachable.
      idirafter = "\n-idirafter\n${gccPrefix}/include\n";
      writeFile =
        path: contents:
        "printf -- '%s\\n' ${lib.escapeShellArg contents} > \"${path}\"";
    in
    lib.concatMapStrings (
      t:
      let
        cfg = "${dir}/${t}.cfg";
      in
      ''
        mkdir -p ${dir}
        ${writeFile cfg base}
        ${lib.concatMapStringsSep "\n" (
          driver: writeFile "${dir}/${t}-${driver}.cfg" (base + idirafter)
        ) [
          "clang"
          "clang++"
          "clang-cpp"
        ]}
      ''
    ) triples;

  # The environment TheRock's sub-builds read: the search paths above, the
  # CMake and pkg-config prefixes of the build inputs, and the offline
  # settings of Tensile's pip install.
  buildEnv =
    searchPaths
    // {
      CMAKE_PREFIX_PATH = cmakePrefixPath;
      PKG_CONFIG_PATH = lib.makeSearchPathOutput "dev" "lib/pkgconfig" buildInputs;
      # Tensile keeps compiled helper kernels in ~/.tensile for later builds
      # on the machine; a build has no home directory. Its pip install runs
      # against the build Python's packages, offline.
      TENSILE_DISABLE_HELPER_CACHE = "1";
      PIP_NO_INDEX = "1";
      PIP_NO_BUILD_ISOLATION = "1";
    };
  envExports = lib.concatMapStringsSep "\n" (
    k: "export ${k}=${lib.escapeShellArg (builtins.getAttr k buildEnv)}"
  ) (lib.attrNames buildEnv);

  # The compiler half, built once and reused: default.nix drops its stage into
  # the build tree marked prebuilt, so the superproject links against it instead
  # of recompiling LLVM whenever a non-compiler input changes.
  compiler = import ./compiler.nix {
    inherit lib cmake ninja git pkg-config python autoconf automake bison flex libtool perl texinfo xxd makeWrapper gfortran13;
    inherit hostCC hostStdenv src clangCfg envExports buildInputs searchPaths amdgpuTarget version;
  };
in
hostStdenv.mkDerivation {
  pname = "rocm-therock";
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

  # nixpkgs' compiler wrapper adds hardening flags to each compile, such as
  # -D_FORTIFY_SOURCE=3 and -fstrict-flex-arrays=1, which change the code and
  # the warnings of the sub-projects that build with -Werror. TheRock's CI
  # compiler adds none, so neither does this build.
  hardeningDisable = [ "all" ];
  # The run paths come from LDFLAGS at link time; nothing is patched after.
  dontPatchELF = true;
  # stdenv replaces each config.guess and config.sub of the source with a
  # newer copy; LLVM's copy, from which it takes its host and default target,
  # names it x86_64-unknown-linux-gnu, as in TheRock's builds.
  dontUpdateAutotoolsGnuConfigScripts = true;

  cmakeFlags = [
    "-GNinja"
    "-DTHEROCK_ENABLE_ALL=OFF"
    "-DTHEROCK_BUNDLE_SYSDEPS=OFF"
    "-DTHEROCK_AMDGPU_TARGETS=${amdgpuTarget}"
    "-DTHEROCK_DIST_AMDGPU_FAMILIES=dcgpu-all;dgpu-all;igpu-all"
    "-DTHEROCK_ENABLE_BLAS=ON"
    "-DTHEROCK_ENABLE_PRIM=ON"
    "-DTHEROCK_ENABLE_CORE_RUNTIME=ON"
    "-DTHEROCK_ENABLE_BASE=ON"
    "-DTHEROCK_ENABLE_SYSDEPS=ON"
    "-DTHEROCK_ENABLE_COMPILER=ON"
    "-DTHEROCK_ENABLE_HIP_RUNTIME=ON"
    "-DTHEROCK_ENABLE_KPACK=ON"
    "-DTHEROCK_ENABLE_CORE_AMDSMI=ON"
    "-DTHEROCK_ENABLE_SYSDEPS_LIBNL=ON"
    "-DTHEROCK_ENABLE_SYSDEPS_LIBMNL=ON"
    "-DTHEROCK_ENABLE_HOST_BLAS=ON"
    "-DTHEROCK_ENABLE_ROCPROFV3=ON"
    "-DTHEROCK_ENABLE_AQLPROFILE=ON"
    "-DTHEROCK_ENABLE_ELFIO=ON"
    "-DTHEROCK_ENABLE_SPDLOG=ON"
    "-DTHEROCK_ENABLE_SUPPORT=ON"
    # The artifact splitter expects zstd-compressed code objects and a matching
    # device target in every fat binary; this build's BLAS artifacts are neither,
    # so keep the artifacts unsplit. The engine links the prefix libraries, not
    # these manifests.
    "-DTHEROCK_FLAG_KPACK_SPLIT_ARTIFACTS=OFF"
    # LLVM's links take several GB each; two at a time, with Flang's compiles
    # held to eight, keep the compiler build within memory.
    "-DLLVM_PARALLEL_LINK_JOBS=2"
    "-DFLANG_PARALLEL_COMPILE_JOBS=8"
    # hsa-runtime64's install RPATH differs from its build RPATH; with Ninja
    # that would need a relink on install, which Ninja cannot do.
    "-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON"
    # amdsmi's python interface wants the site-packages dir to install into.
    "-Damdsmi_CMAKE_ARGS=-DAMDSMI_SYSTEM_PYTHON_SITELIB=lib/python3/site-packages"
    # LLVM's spirv-llvm-translator FetchContents SPIRV-Headers from GitHub;
    # point it at the vendored copy so the build stays offline. The translator
    # takes its include dir from LLVM_EXTERNAL_SPIRV_HEADERS_SOURCE_DIR, so
    # that is the variable to set; the flag must reach the amd-llvm sub-project's
    # own cmake invocation, not just the super-project's.
    "-Damd-llvm_CMAKE_ARGS=-DLLVM_EXTERNAL_SPIRV_HEADERS_SOURCE_DIR=${src}/third-party/spirv-headers"
  ];

  preConfigure =
    # nixpkgs' libnl and libmnl ship no .pc files, so amdsmi's pkg-config
    # lookups fail; write minimal ones pointing at the store paths.
    ''
      ${envExports}
      export CMAKE_BUILD_PARALLEL_LEVEL=$NIX_BUILD_CORES
      # The compiler stage from compiler.nix, marked prebuilt so the
      # superproject reuses it instead of recompiling LLVM. Store files are
      # read-only; make the copy writable for clangCfg below.
      mkdir -p build/compiler/amd-llvm/stage
      cp -a ${compiler}/. build/compiler/amd-llvm/stage/
      chmod -R u+w build/compiler/amd-llvm/stage
      touch build/compiler/amd-llvm/stage.prebuilt
      mkdir -p $NIX_BUILD_TOP/pcshims/lib/pkgconfig
      ${
        lib.concatMapStrings (
          { name, pkg, nl, inc }:
          let
            dev = lib.getDev pkg;
          in
          ''
            cat > $NIX_BUILD_TOP/pcshims/lib/pkgconfig/${name}.pc <<EOF
            prefix=${dev}
            exec_prefix=${dev}
            libdir=${dev}/lib
            includedir=${inc}

            Name: ${name}
            Description: ${name} library
            Version: ${pkg.pname or "0"}
            Libs: -L${dev}/lib -l${nl}
            Cflags: -I${inc}
            EOF
          ''
        ) [
          { name = "libnl-3.0"; pkg = libnl; nl = "nl-3"; inc = "${lib.getDev libnl}/include/libnl3"; }
          { name = "libnl-genl-3.0"; pkg = libnl; nl = "nl-genl-3"; inc = "${lib.getDev libnl}/include/libnl3"; }
          { name = "libnl-route-3.0"; pkg = libnl; nl = "nl-route-3"; inc = "${lib.getDev libnl}/include/libnl3"; }
          { name = "libnl-nf-3.0"; pkg = libnl; nl = "nl-nf-3"; inc = "${lib.getDev libnl}/include/libnl3"; }
          { name = "libmnl"; pkg = libmnl; nl = "mnl"; inc = "${lib.getDev libmnl}/include"; }
        ]
      }
      export PKG_CONFIG_PATH="$NIX_BUILD_TOP/pcshims/lib/pkgconfig:$PKG_CONFIG_PATH"
      # Build-time tools and Python modules link the bundled libraries through
      # their dist dirs, but CMAKE_BUILD_WITH_INSTALL_RPATH gives them the
      # install rpath, which only resolves in the final prefix; put the dist
      # dirs of every bundled sub-project on the loader path so they run during
      # the build. The dirs need not exist yet; the loader skips what is absent.
      export LD_LIBRARY_PATH="${lib.concatStringsSep ":" (
        map (d: "$PWD/build/${d}") [
          "compiler/amd-comgr/dist/lib"
          "compiler/amd-llvm/dist/lib/llvm/lib"
          "compiler/hipify/dist/lib"
          "core/ROCR-Runtime/dist/lib"
          "core/amdsmi/dist/lib"
          "core/clr/dist/lib"
          "core/roctracer/dist/lib"
          "core/rocprofiler-register/dist/lib"
          "core/rocm-kpack/dist/lib"
          "core/rocminfo/dist/lib"
          "base/rocm_smi_lib/dist/lib"
          "profiler/rocprofiler-sdk/dist/lib"
          "math-libs/BLAS/origami/dist/lib"
          "math-libs/BLAS/rocRoller/dist/lib"
          "math-libs/BLAS/hipBLAS-common/dist/lib"
          "math-libs/BLAS/hipBLAS/dist/lib"
          "math-libs/BLAS/hipBLASLt/dist/lib"
          "math-libs/BLAS/rocBLAS/dist/lib"
          "math-libs/support/mxDataGenerator/dist/lib"
          "math-libs/rocRAND/dist/lib"
          "math-libs/rocPRIM/dist/lib"
          "math-libs/rocThrust/dist/lib"
          "third-party/fmt/dist/lib"
          "third-party/spdlog/dist/lib"
          "third-party/yaml-cpp/dist/lib"
          "third-party/msgpack-cxx/dist/lib"
          "third-party/libdivide/dist/lib"
          "third-party/elfio/dist/lib"
          "third-party/googletest/dist/lib"
          "third-party/simde/dist/lib"
          "third-party/Catch2/dist/lib"
          "third-party/eigen/dist/lib"
          "third-party/fftw3/dist/lib"
          "third-party/flatbuffers/dist/lib"
          "third-party/FunctionalPlus/dist/lib"
          "third-party/nlohmann-json/dist/lib"
          "third-party/frugally-deep/dist/lib"
          "third-party/SuiteSparse/dist/lib"
          "third-party/host-blas/host-blas/dist/lib/host-math/lib"
        ]
      )}:$LD_LIBRARY_PATH"
    ''
    +
    # The clang config files, beside the clang TheRock builds, in the build
    # tree and in its stage directory, which the install keeps. preConfigure
    # runs at the source root, where the build tree is $PWD/build.
    clangCfg "$PWD/build/compiler/amd-llvm/build/bin"
    + clangCfg "$PWD/build/compiler/amd-llvm/stage/lib/llvm/bin";

  buildPhase = ''
    runHook preBuild
    cmake --build . --parallel "$NIX_BUILD_CORES"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    cmake --install .
    # Some TheRock sub-projects install libraries whose run paths name the
    # directories they linked from in the build tree; drop those entries. The
    # build phase runs inside the build tree, so that is $PWD.
    bash ${./drop-build-rpaths.sh} $out "$PWD"
    # The tree's binaries reach their system libraries through $ORIGIN-relative
    # run paths into lib/rocm_sysdeps, which bundling would have filled; with
    # bundling off, place nixpkgs' libraries there so those paths resolve.
    mkdir -p $out/lib/rocm_sysdeps/lib
    for libdir in ${lib.concatStringsSep " " (lib.splitString ":" (lib.makeLibraryPath buildInputs))}; do
      for f in "$libdir"/lib*.so*; do
        [ -e "$f" ] && ln -sf "$f" $out/lib/rocm_sysdeps/lib/
      done
    done
    # The CMake files of the tree read /var/empty/rocm where TheRock's
    # sources have /opt/rocm, as the CMake setup hook of nixpkgs rewrote
    # them; in the tree, those fallbacks are the tree itself. No match is
    # not an error; grep's exit status must not fail the phase under pipefail.
    { grep -rlIZ --include='*.cmake' /var/empty/rocm $out || true; } |
      xargs -0 -r sed -i "s|/var/empty/rocm|$out|g"
    # HIP's programs read ROCM_PATH and HIP_PATH, which name the tree.
    for program in $out/bin/hipcc $out/bin/hipconfig; do
      if [ -x "$program" ]; then
        wrapProgram "$program" \
          --set-default ROCM_PATH $out \
          --set-default HIP_PATH $out \
          --set-default HIP_PLATFORM amd
      fi
    done
    runHook postInstall
  '';

  meta = {
    description = "ROCm 10.2, built from TheRock's sources for ${amdgpuTarget}";
    homepage = "https://github.com/ROCm/TheRock";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
}
