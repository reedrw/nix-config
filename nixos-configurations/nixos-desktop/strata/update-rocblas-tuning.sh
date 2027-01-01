#! /usr/bin/env bash
# Regenerate rocblas/<arch>-mp<N>-rocblas-<version>.txt: the prompt-path
# rocBLAS tuning table for this card and the TheRock ROCm the engine links
# against. Compiles the engine tree's tune_rocblas (terminal/tools/hip) with
# that ROCm's clang and runs it on the GPU (Qwen4's dense FP16 shapes, a few
# minutes).
#
# Rerun after a ROCm bump: solution indices belong to one rocBLAS build, and
# the engine ignores a table whose header (arch, version, lib hash, mp) does
# not match the loaded library, falling back to rocBLAS's own kernels.
set -euo pipefail
cd "$(dirname "$0")"

repo=$(git -C ../../.. rev-parse --show-toplevel)
src=${SRC:-$(nix build --no-link --print-out-paths "$repo#nixosConfigurations.nixos-desktop.config.custom.strata.enginePackage.src")}
rocm=${ROCM:-$(nix build --no-link --print-out-paths "$repo#rocm-therock")}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$rocm/lib/llvm/bin/clang++" -O2 -std=c++17 -D__HIP_PLATFORM_AMD__=1 \
  -I"$rocm/include" "$src/terminal/tools/hip/tune_rocblas.cpp" \
  -o "$work/tune_rocblas" -L"$rocm/lib" -Wl,-rpath,"$rocm/lib" -lrocblas -lamdhip64

probe=$("$work/tune_rocblas" --probe)
echo "$probe"
arch=$(sed -n 's/.*device_arch=\([a-z0-9_]*\).*/\1/p' <<<"$probe")
mp=$(sed -n 's/.* mp=\([0-9]*\).*/\1/p' <<<"$probe")
ver=$(sed -n 's/.* version_tag=\([^ ]*\).*/\1/p' <<<"$probe")
out="rocblas/${arch}-mp${mp}-rocblas-${ver}.txt"
echo "writing $out"
"$work/tune_rocblas" --qwen4 --tuning-out "$out"
