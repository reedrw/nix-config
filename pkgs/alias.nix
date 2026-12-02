self: pkgs:
let
  inherit (pkgs) lib;
in
{
  # removed in 26.11; TODO: find replacement
  adbfs-rootless = pkgs.mv.version "adbfs-rootless" "0-unstable-2023-03-21";

  # last gtk easyeffects version
  easyeffects = pkgs.mv.version "easyeffects" "7.2.5";

  adwsteamgtk = pkgs.mv.tip.adwsteamgtk;

  librepods = pkgs.librepods.overrideAttrs (old: {
    patches = (old.patches or []) ++ [
      ./patches/librepods/pa-eol-deadlock.patch
    ];
  });

  lockProgram = self.i3lock-fancy.override {
    screenshotCommand = "${lib.getExe pkgs.maim} -u";
  };

  nix = (pkgs.lixPackageSets.latest.lix.overrideAttrs (old: {
    doCheck = false;
    doInstallCheck = false;
    patches = (old.patches or []) ++ [
      ./patches/nix/compadd.patch
    ];
  })).override {
    aws-sdk-cpp = null;
  };

  nixos-option = pkgs.nixos-option.override {
    inherit (self) nix;
  };

  updog = pkgs.updog.overrideAttrs (old: {
    patches = (old.patches or []) ++ [
      ./patches/updog/username.patch
    ];
  });
}
