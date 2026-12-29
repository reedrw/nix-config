# The ROCm nightly the engine is built against: TheRock's wheel SDKs from
# https://nightly.repo.amd.com (whl-next, 10.4.0a20261229), merged into one
# prefix. Three repairs the wheel needs on NixOS:
#
# - its ld.lld is a stub that segfaults at exec and its real lld has a
#   corrupted GNU hash table, and lld 23's LTO backend cannot read clang 24's
#   amdgpu bitcode either — so lld is rebuilt from the SDK's own static
#   libraries and libLLVM.so.24.0git, inside this derivation.
# - its repack tool and the Nix fixups leave some LOAD segments with a
#   p_offset not congruent to p_vaddr, which glibc's loader rejects;
#   fix-elf.py repairs them after autoPatchelf has run.
# - the SDK's tools live in _rocm_sdk_* trees the wheel layout expects;
#   rocm-mklinks.py materialises their .devel_links manifests into the
#   merged prefix.
{ pkgs ? import <nixpkgs> {} }:
let
  gcc = pkgs.stdenv.cc.cc;
  gccLib = gcc.lib;
  inherit (pkgs) glibc;
  glibcDev = pkgs.glibc.dev;
  gcclib = "${gcc}/lib/gcc/x86_64-unknown-linux-gnu/16.2.0";
  version = "10.4.0a20261229";
  # The wheels, from https://nightly.repo.amd.com/rocm/core/whl-next/ (the
  # server 404s some parallel fetchurl retries, so each wheel is fetched once
  # and its store path reused; builtins.fetchurl keeps this pure-eval safe).
  # Bump together when rolling the nightly.
  wheel = dir: file: sha256: builtins.fetchurl {
    url = "https://nightly.repo.amd.com/rocm/core/whl-next/${dir}/${file}-${version}-py3-none-linux_x86_64.whl";
    inherit sha256;
  };
  srcs = [
    (wheel "rocm-sdk-core" "rocm_sdk_core" "74837355f43b780ab580ccf01b906e9c504dcf2f5a370f20eb6e684347a599cf")
    (wheel "rocm-sdk-devel" "rocm_sdk_devel" "74a1a1fd04b51c5da0b8dd7747baaaa4369538261840438390b58970fafc3627")
    (wheel "rocm-sdk-libraries" "rocm_sdk_libraries" "ca735115abb6d17c8545af8c0d613756f78c43b22c7cc82615739ce572f36a74")
    (wheel "rocm-sdk-device-gfx1030" "rocm_sdk_device_gfx1030" "05d68ee1a7725ccd8e1dc364e155dc4f5dc3eef42f1d95dc89b284dae0e8ee06")
  ];
  # The nightly wheel's own ld.lld is a broken stub (segfaults at exec) and its
  # real lld has a corrupted GNU hash table; lld 23's LTO backend cannot read
  # clang 24's amdgpu bitcode either. Rebuild lld from the SDK's own static
  # libraries and libLLVM.so.24.0git, inside this derivation (one derivation,
  # no circular input).
  lldMain = pkgs.writeText "lld-main.cpp" ''
    #include "lld/Common/Driver.h"
    #include <llvm/Support/raw_ostream.h>

    namespace lld {
    namespace elf { bool link(llvm::ArrayRef<const char *>, llvm::raw_ostream &, llvm::raw_ostream &, bool, bool); }
    namespace coff { bool link(llvm::ArrayRef<const char *>, llvm::raw_ostream &, llvm::raw_ostream &, bool, bool); }
    namespace mingw { bool link(llvm::ArrayRef<const char *>, llvm::raw_ostream &, llvm::raw_ostream &, bool, bool); }
    namespace macho { bool link(llvm::ArrayRef<const char *>, llvm::raw_ostream &, llvm::raw_ostream &, bool, bool); }
    namespace wasm { bool link(llvm::ArrayRef<const char *>, llvm::raw_ostream &, llvm::raw_ostream &, bool, bool); }
    }

    int main(int argc, char **argv) {
      const lld::DriverDef drivers[] = {
          {lld::WinLink, lld::coff::link}, {lld::Gnu, lld::elf::link},
          {lld::MinGW, lld::mingw::link},  {lld::Darwin, lld::macho::link},
          {lld::Wasm, lld::wasm::link},
      };
      auto r = lld::lldMain(llvm::ArrayRef<const char *>(argv, argv + argc),
                            llvm::outs(), llvm::errs(),
                            llvm::ArrayRef<lld::DriverDef>(drivers));
      return r.retCode;
    }
  '';
  # The wheel's repack tool leaves some LOAD segments with a p_offset that is
  # not congruent to p_vaddr, which glibc's loader rejects; repair them.
  # autoPatchelf's RPATH rewrite moves the phdr table and breaks the
  # congruence of the phdr's own LOAD segment, so the repair must run after
  # it: registered as a postFixup hook, listed after autoPatchelfHook in
  # nativeBuildInputs, which fixes the hook registration order.
  elfFixHook = pkgs.runCommand "strata-elf-fix-hook" { } ''
    mkdir -p $out/nix-support
    cat > $out/nix-support/setup-hook <<'EOF'
    postFixupHooks+=(strataElfFix)
    strataElfFix() {
      find $out -name '*.so*' -type f \
        -exec ${pkgs.python3}/bin/python3 ${./fix-elf.py} {} + >/dev/null \
        || echo "strata-elf-fix: failed" >&2
    }
    EOF
  '';
in
pkgs.stdenv.mkDerivation {
  pname = "rocm-nightly";
  inherit version srcs;
  nativeBuildInputs = [ pkgs.unzip pkgs.python3 pkgs.autoPatchelfHook elfFixHook pkgs.lld ];
  buildInputs = [ pkgs.zlib pkgs.stdenv.cc.cc.lib pkgs.glibc ];
  unpackPhase = ''
    for w in $srcs; do unzip -q -o "$w"; done
  '';
  sourceRoot = ".";
  installPhase = ''
    mkdir -p $out
    cp -a _rocm_sdk_core/. $out/
    cp -a _rocm_sdk_devel/. $out/
    cp -a _rocm_sdk_libraries/. $out/
    python3 ${./rocm-mklinks.py} $out \
      rocm_sdk_devel/.devel_links/devel.json \
      _rocm_sdk_libraries/.devel_links/gfx1030.json

    # Rebuild the SDK's lld against its own libLLVM (see lldMain above).
    # gcc, not the SDK's clang++ stub: installPhase runs before autoPatchelf
    # fixes the stub's interpreter.
    ${gcc}/bin/gcc -O2 -std=c++17 \
      -isystem ${gcc}/include/c++/16.2.0 \
      -isystem ${gcc}/include/c++/16.2.0/x86_64-unknown-linux-gnu \
      -isystem ${glibcDev}/include \
      -B${gcclib} \
      -I$out/lib/llvm/include -c ${lldMain} -o $out/.lld-main.o
    ${pkgs.lld}/bin/ld.lld \
      ${glibc}/lib/crt1.o ${glibc}/lib/crti.o ${gcclib}/crtbeginS.o \
      $out/.lld-main.o \
      --start-group \
      $out/lib/llvm/lib/liblldELF.a $out/lib/llvm/lib/liblldCommon.a \
      $out/lib/llvm/lib/liblldCOFF.a $out/lib/llvm/lib/liblldMachO.a \
      $out/lib/llvm/lib/liblldMinGW.a $out/lib/llvm/lib/liblldWasm.a \
      --end-group \
      $out/lib/llvm/lib/libLLVM.so.24.0git \
      $out/lib/rocm_sysdeps/lib/librocm_sysdeps_zstd.so.1 \
      $out/lib/rocm_sysdeps/lib/librocm_sysdeps_z.so.1 \
      $out/lib/rocm_sysdeps/lib/librocm_sysdeps_liblzma.so.5 \
      -L${gccLib}/lib -L${glibc}/lib -L${gcclib} \
      -lstdc++ -lgcc -lm -lpthread -ldl -lrt -lc \
      ${gcclib}/crtendS.o ${glibc}/lib/crtn.o \
      -dynamic-linker ${glibc}/lib/ld-linux-x86-64.so.2 \
      -rpath $out/lib/llvm/lib -rpath $out/lib/rocm_sysdeps/lib \
      -rpath ${gccLib}/lib -rpath ${glibc}/lib -rpath ${gcclib} \
      -o $out/lib/llvm/bin/ld.lld
    chmod +x $out/lib/llvm/bin/ld.lld
    rm $out/.lld-main.o
  '';
  autoPatchelfIgnoreMissingDeps = true;
}
