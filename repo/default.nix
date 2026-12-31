{ config, inputs, self, nixConfig, ... }:

let
  versionSuffix = "${builtins.substring 0 8 (inputs.self.lastModifiedDate or inputs.self.lastModified)
                  }_${inputs.self.shortRev or "dirty"}";

  nixpkgs-options.nixpkgs = {
    overlays = import ../pkgs/overlays.nix {
      flake = inputs.self;
    };
    config = import ../pkgs/config.nix;
  };

  root = ../.;

  lib = inputs.nixpkgs.lib;

  util = { inherit nixpkgs-options nixConfig versionSuffix root; } // {
    importFlake = path: (import inputs.flake-compat {
      src = path;
      useBuiltinsFetchTree = true;
    }).defaultNix;

    pkgsForSystem = src: system:
      import src (nixpkgs-options.nixpkgs // {
          inherit system;
      });

    rootAbsolute' = hostName:
      lib.removeSuffix "\n" (builtins.readFile "${root}/nixos-configurations/${hostName}/.flake-path");
  };

  mkUserHomeModules = hostname: users: {
    "${hostname}".userHomeModules = lib.mergeAttrsList (map (user: {
      "${user}" = if lib.hasAttr "${user}@${hostname}" config.ezConfigs.home.users
        then "${user}@${hostname}"
        else user;
    }) users);
  };
in
{
  imports = [
    ./extraEzModules.nix
    inputs.git-hooks-nix.flakeModule
  ];

  ezConfigs = {
    inherit root;

    globalArgs = {
      inherit inputs util self;
    };

    home.users = lib.genAttrs [
      "reed"
      "nixos"
      "reed@nixos-desktop"
      "reed@nixos-t400"
      "reed@nixos-t480"
      "reed@nixos-vm"
    ] (n: { nameFunction = _: n; });

    nixos.hosts = lib.mergeAttrsList [
      (mkUserHomeModules "nixos-desktop"  [ "reed" ])
      (mkUserHomeModules "nixos-t480"     [ "reed" ])
      (mkUserHomeModules "nixos-t400"     [ "reed" ])
      (mkUserHomeModules "nixos-vm"       [ "reed" ])
      { nixos-iso.userHomeModules = [ "nixos" ]; }
    ];
  };

  perSystem = { config, system, ... }: let
    pkgs = util.pkgsForSystem inputs.nixpkgs system;
  in {
    _module.args = { inherit pkgs; };
    imports = [ ./git-hooks ];
    # packages = pkgs.myPkgs;
    legacyPackages = pkgs.myPkgs // { inherit util; };

    devShells.default = pkgs.mkShell {
      name = "nix-config";
      packages = with pkgs; [
        doppler
        git
        home-manager
        ncurses
        nix
        nix-update
        update-all
      ] ++ config.pre-commit.settings.enabledPackages;
      # plugins/typecheck.sh typechecks the extensions against Pi's npm tree
      # (not on PATH: the runtime CLI is Pi-Bolt, home-modules/extra/pi).
      PI_CODING_AGENT_MONOREPO = "${pkgs.unstable.pi-coding-agent}/lib/node_modules/pi-monorepo";
      inherit (config.pre-commit.settings) shellHook;
      SHELLCHECK_OPTS = "-e SC1008";
    };
  };
}
