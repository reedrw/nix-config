{
  lib,
  inputs,
  appendOverlays,
  makeRustPlatform,
  fetchFromGitHub,
  patchelf,
  stdenv
}:
let
  sources = (inputs.self.legacyPackages."${stdenv.hostPlatform.system}".util.importFlake ./sources).inputs;
  inherit (appendOverlays [ (import sources.rust-overlay) ]) rust-bin;

  rustPlatform = let
    rustBin = rust-bin.stable.latest.default;
  in makeRustPlatform {
    cargo = rustBin;
    rustc = rustBin;
  };
in
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "linuwux-runtime";
  version = "26.09.28.4";

  src = fetchFromGitHub {
    owner = "brcly";
    repo = "linuwux-runtime";
    tag = "v${finalAttrs.version}";
    hash = "sha256-LSe96TqmNLRQ6pkMXZlahlv9C1R7OwbJLqAVsjWtNU0=";
  };

  cargoHash = "sha256-J3eeXYKn11KEuTvVV4DbtWHtpOYgg5qX0kmeuFJSXIc=";

  nativeBuildInputs = [ patchelf ];

  # The shared object is produced by the xtask linker driver (export map,
  # constructor ordering checks, strip), not by a plain `cargo build`.
  buildPhase = ''
    runHook preBuild
    cargo xtask build --output "$PWD/LinUwUx.so"
    runHook postBuild
  '';

  # Upstream's launcher lives as a heredoc inside install.sh; render it with
  # the store path so the wrapper stays in sync with upstream.
  installPhase = ''
    runHook preInstall
    install -Dm0644 LinUwUx.so "$out/lib/LinUwUx.so"
    mkdir -p "$out/bin"
    {
      echo 'cat <<EOF'
      sed -n '/^cat >"$BIN_PATH" <<EOF$/,/^EOF$/p' install.sh | sed '1d'
    } | LIB_PATH="$out/lib/LinUwUx.so" BIN_PATH="$out/bin/linuwux" bash > "$out/bin/linuwux"
    grep -q 'LD_PRELOAD' "$out/bin/linuwux"
    chmod 0755 "$out/bin/linuwux"
    runHook postInstall
  '';

  doCheck = false;

  # fixupPhase bakes a RUNPATH into *our* glibc's lib directory — wrong for an
  # LD_PRELOAD shim: preloaded into a newer-glibc process (e.g. Bottles' FHS
  # env), it pins the old libm and every later dlopen() of a newer-glibc
  # library fails on versioned symbols (kills winealsa/winepulse). Dropping the
  # RUNPATH lets the host process's loader supply libc/libm.
  postFixup = ''
    patchelf --remove-rpath "$out/lib/LinUwUx.so"
    patchelf --print-rpath "$out/lib/LinUwUx.so" | grep -q . && {
      echo "error: LinUwUx.so still has a RUNPATH" >&2
      exit 1
    }
    true
  '';

  meta = {
    description = "LD_PRELOAD compatibility runtime for Windows games under Wine/Proton";
    homepage = "https://github.com/brcly/linuwux-runtime";
    license = lib.licenses.agpl3Plus;
    platforms = [ "x86_64-linux" ];
    mainProgram = "linuwux";
  };
})
