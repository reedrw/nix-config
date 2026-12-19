{ config, pkgs, util, ... }:
let
  sources = (util.importFlake ./sources).inputs;
  discord-phoenix = pkgs.wrapPackage config.programs.nixcord.finalPackage.phoenix (x: ''
    #! ${pkgs.runtimeShell} -e
    preload="${pkgs.better-discord-embeds}/lib/libbetter_discord_embeds.so"
    if [[ -f /run/wrappers/bin/mullvad-exclude ]]; then
      exec /run/wrappers/bin/mullvad-exclude env LD_PRELOAD="$preload" ${x} "$@"
    else
      exec env LD_PRELOAD="$preload" ${x} "$@"
    fi
  '');
in
{
  imports = [
    sources.nixcord.homeModules.nixcord
  ];

  home.packages = [ discord-phoenix ];

  programs.nixcord = {
    enable = true;
    discord.phoenix = {
      enable = true;
      clientMod = "sunbird";
      installPackage = false;
    };
    config.plugins.sunbird = {
      clear-urls.enable = true;
      fakenitro.enable = true;
      no-blocked-messages.enable = true;
      silent-typing = {
        enable = true;
        enabled = false;
        show_button = true;
      };
      translate.enable = true;
    };
  };

  custom.persistence.directories = [
    ".local/share/discord-phoenix"
  ];
}
