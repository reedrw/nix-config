{
  lib,
  rustPlatform,
}:
rustPlatform.buildRustPackage {
  pname = "youtube-embed-frames";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
      ./embed.js
    ];
  };

  cargoHash = "sha256-CePBFpZY755lmmu4S49A+SUIom/1xckHSosqyRNz2UI=";

  cargoBuildFlags = [ "--lib" ];
  doCheck = false;

  # The cdylib's exports are the interposition; keep them.
  strictDeps = true;

  meta = {
    description = "YouTube embed frame scripts for Discord Phoenix's CEF web view host";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.fromSource ];
  };
}
