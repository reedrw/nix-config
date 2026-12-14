{ osConfig, lib, util, rootAbsolute, self, ... }:

{

  # Must be applied, not at flake level, so that it inherits per-system
  # nixpkgs overlays and configuration.
  _module.args = {
    rootAbsolute = util.rootAbsolute' osConfig.networking.hostName;
    hosts = self.nixosConfigurations;
  };

  nix = {
    package = lib.mkDefault osConfig.nix.package;
    settings.use-xdg-base-directories = true;
  };

  xdg.dataFile."home-manager/tree-version".text = util.versionSuffix;

  xdg.configFile = {
    "nixpkgs/config.nix".text = ''
      import ${rootAbsolute}/pkgs/config.nix
    '';
    # "nixpkgs/overlays.nix".text = ''
    #   import ${pkgs.flakePath}/pkgs/overlays.nix {}
    # '';
  };

  custom.persistence.directories = [
    ".local/share/nix"
    ".local/state/nix"
    ".cache/nix"
  ];
}
