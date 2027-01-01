inputs:
self: pkgs:
let
  myPkgs = {
    better-discord-embeds = pkgs.callPackage ./better-discord-embeds { };
    gc = pkgs.callPackage ./gc { };
    jdownloader = pkgs.callPackage ./jdownloader { };
    ldp = self.callPackage ./ldp { };
    linuwux-runtime = pkgs.callPackage ./linuwux-runtime { inherit inputs; };
    mountiso = pkgs.callPackage ./mountiso { };
    pi-bolt = pkgs.callPackage ./pi-bolt { };
    rocm-therock = pkgs.callPackage ./rocm-therock { };
    strataPackages = pkgs.callPackage ./strata { };
    unscene = self.callPackage ./unscene { };
    update-all = pkgs.callPackage ./update-all { };
    wheelwizard-unwrapped = pkgs.callPackage ./wheelwizard/unwrapped.nix { };
    wheelwizard = pkgs.callPackage ./wheelwizard { };
    why-diff = pkgs.callPackage ./why-diff { };
    xdcc-dl = pkgs.callPackage ./xdcc-dl { };
    xdcc-tar = pkgs.callPackage ./xdcc-tar { };
  };
in
{
  inherit myPkgs;
} // myPkgs
