{ config, pkgs, lib, util, ... }:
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

  home.activation.extraDiscordSettings = let
    extraSettings = {
      "desktop.system.minimize_to_tray" = "false";
      "desktop.appearance.follow_system" = "true";
      "desktop.appearance".reduced_motion = true;
      "desktop.appearance".sync_reduced_motion = false;

      "libdiscord.user_settings.motion_overrides" = lib.fix (self: {
        gif_auto_play = true;
        animate_emoji = true;
        animate_stickers = true;
        over = {
          inherit (self) gif_auto_play animate_emoji;
          # 0 = always animate (1 = on interaction, 2 = never)
          animate_stickers = 0;
        };
      });
    };
    jqApplySettings = ''
      reduce ($settings | keys_unsorted[]) as $k (
        .;
        if ($settings[$k] | type) == "object" then
          .[$k] = ((.[$k] // "{}")
            | (if type == "string" then fromjson else . end)
            + $settings[$k]
            | tojson)
        else
          .[$k] = $settings[$k]
        end)
    '';
  in config.lib.dag.entryAfter [ "writeBoundary" ] ''
    set -euo pipefail
    config_dir="${config.programs.nixcord.discord.phoenix.configDir}"
    mkdir -p "$config_dir"
    prefs="$config_dir/device_prefs.json"
    { cat "$prefs" 2>/dev/null || echo '{}'; } |
      ${lib.getExe pkgs.jq} --argjson settings '${builtins.toJSON extraSettings}' '${jqApplySettings}' \
        > "$prefs.tmp" && mv "$prefs.tmp" "$prefs"
  '';

  custom.persistence.directories = [
    ".local/share/discord-phoenix"
  ];
}
