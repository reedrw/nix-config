{ config, pkgs, util, ... }:
let
  sources = (util.importFlake ./sources).inputs;
  # Ad blocking and blocked-embed recovery for YouTube embeds, injected
  # through Phoenix's CEF web view host beside Sunbird's own preload; see
  # pkgs/better-discord-embeds/ for what and why.
  phoenix =
    pkgs.wrapEnv config.programs.nixcord.finalPackage.phoenix {
      LD_PRELOAD = "${pkgs.better-discord-embeds}/lib/libbetter_discord_embeds.so";
    };
in
{
  imports = [
    sources.nixcord.homeModules.nixcord
  ];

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

  home.packages = [
    (pkgs.mullvadExclude phoenix)
  ];

  custom.persistence.directories = [
    ".local/share/discord-phoenix"
  ];
}
