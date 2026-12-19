{
  lib,
  rustPlatform,
}:
rustPlatform.buildRustPackage {
  pname = "better-discord-embeds";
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

  cargoHash = "sha256-k8TkP7fOB/pDzvM/TwNiNnEaLzFHGk2yswR+j+cA7Wk=";

  cargoBuildFlags = [ "--lib" ];
  doCheck = false;

  # The cdylib's exports are the interposition; keep them.
  strictDeps = true;

  meta = {
    description = "Ad blocking and blocked-embed recovery for YouTube embeds in Discord Phoenix's CEF web view host";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.fromSource ];
  };
}
