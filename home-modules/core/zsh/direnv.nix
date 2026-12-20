{
  config,
  lib,
  pkgs,
  util,
  ...
}:
let
  sources = (util.importFlake ./plugins).inputs or {};

  # Pre-bake the hook script instead of forking direnv-instant (`eval "$(hook zsh)"`)
  # on every shell start. Saves ~3ms per prompt.
  direnvInstantHook = pkgs.runCommand "direnv-instant-zsh-hook" { } ''
    ${config.programs.direnv-instant.package}/bin/direnv-instant hook zsh > $out
  '';
in
{
  imports = [
    sources.direnv-instant.homeModules.direnv-instant
  ];

  programs = {
    direnv = {
      enable = true;
      nix-direnv = {
        enable = true;
      };
      config = {
        hide_env_diff = true;
        load_dotenv = true;
      };
      # direnv-instant mkForces direnv's own hook only while its integration is
      # enabled; without this, HM adds the slow standard `direnv hook zsh`.
      enableZshIntegration = false;
    };
    direnv-instant = {
      enable = true;
      enableZshIntegration = false;
    };
    zsh.initContent = lib.mkAfter ''
      source ${direnvInstantHook}
    '';
  };

  custom.persistence.directories = [
    ".local/share/direnv"
  ];
}
