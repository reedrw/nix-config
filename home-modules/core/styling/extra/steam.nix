{ pkgs, lib, config, ... }:

{
  options.stylix.targets.steam.enable = lib.mkEnableOption "Enable AdwSteamGtk theme";
  config = lib.mkIf config.stylix.targets.steam.enable {
    home.activation.updateSteamTheme = config.lib.dag.entryAfter [ "writeBoundary" "dconfSettings" ] ''
      ${lib.getExe pkgs.adwsteamgtk} -i
    '';

    dconf.settings."io/github/Foldex/AdwSteamGtk".prefs-install-custom-css = true;

    xdg.configFile."AdwSteamGtk/custom.css".text =
      let
        c = config.lib.stylix.colors;
        light = config.stylix.polarity == "light";
        shade = if light then "rgba(0, 0, 6, 0.07)" else "rgba(0, 0, 6, 0.25)";
        strongShade = if light then "rgba(0, 0, 6, 0.12)" else "rgba(0, 0, 0, 0.36)";
        darkerShade = if light then "rgba(0, 0, 6, 0.12)" else "rgba(0, 0, 12, 0.9)";
        cardBg = if light then "#${c.base00}" else "rgba(255, 255, 255, 0.08)";
      in ''
        :root
        {
          --adw-color-scheme: ${config.stylix.polarity} !important;

          /* The main accent color and the matching text value */
          --adw-accent-bg-light: #${c.base0D} !important;
          --adw-accent-bg-dark: #${c.base0D} !important;
          --adw-accent-fg: #${c.base00} !important;

          /* destructive-action buttons */
          --adw-destructive-bg-light: #${c.base08} !important;
          --adw-destructive-bg-dark: #${c.base08} !important;
          --adw-destructive-fg: #${c.base00} !important;

          /* Levelbars, entries, labels and infobars */
          --adw-success-bg-light: #${c.base0B} !important;
          --adw-success-bg-dark: #${c.base0B} !important;
          --adw-success-fg: #${c.base00} !important;

          --adw-warning-bg-light: #${c.base0E} !important;
          --adw-warning-bg-dark: #${c.base0E} !important;
          --adw-warning-fg: #${c.base00} !important;

          --adw-error-bg-light: #${c.base08} !important;
          --adw-error-bg-dark: #${c.base08} !important;
          --adw-error-fg: #${c.base00} !important;

          /* Window */
          --adw-window-bg: #${c.base00} !important;
          --adw-window-fg: #${c.base05} !important;

          /* Views - e.g. text view or tree view */
          --adw-view-bg: #${c.base00} !important;
          --adw-view-fg: #${c.base05} !important;

          /* Header bar, search bar, tab bar */
          --adw-headerbar-bg: #${c.base01} !important;
          --adw-headerbar-fg: #${c.base05} !important;
          --adw-headerbar-backdrop: #${c.base00} !important;
          --adw-headerbar-border: #${c.base01} !important;
          --adw-headerbar-shade: ${strongShade} !important;
          --adw-headerbar-darker-shade: ${darkerShade} !important;

          /* Split pane views */
          --adw-sidebar-bg: #${c.base01} !important;
          --adw-sidebar-fg: #${c.base05} !important;
          --adw-sidebar-backdrop: #${c.base00} !important;
          --adw-sidebar-shade: ${strongShade} !important;

          --adw-secondary-sidebar-bg: #${c.base01} !important;
          --adw-secondary-sidebar-fg: #${c.base05} !important;
          --adw-secondary-sidebar-backdrop: #${c.base00} !important;
          --adw-secondary-sidebar-border: ${strongShade} !important;
          --adw-secondary-sidebar-shade: ${strongShade} !important;

          /* Cards, boxed lists */
          --adw-card-bg: ${cardBg} !important;
          --adw-card-fg: #${c.base05} !important;
          --adw-card-shade: ${strongShade} !important;

          /* Dialogs */
          --adw-dialog-bg: #${c.base01} !important;
          --adw-dialog-fg: #${c.base05} !important;

          /* Popovers */
          --adw-popover-bg: #${c.base01} !important;
          --adw-popover-fg: #${c.base05} !important;
          --adw-popover-shade: ${strongShade} !important;

          /* Thumbnails */
          --adw-thumbnail-bg: #${c.base00} !important;
          --adw-thumbnail-fg: #${c.base05} !important;

          /* Miscellaneous */
          --adw-shade: ${shade} !important;
          --adw-banner: #${c.base03} !important;

          --adw-user-offline: #${c.base03} !important;
          --adw-user-online: #${c.base0D} !important;
          --adw-user-ingame: #${c.base0B} !important;

          /* Named accents (libadwaita palette) */
          --adw-accent-blue: #${c.base0D} !important;
          --adw-accent-teal: #${c.base0C} !important;
          --adw-accent-green: #${c.base0B} !important;
          --adw-accent-yellow: #${c.base0A} !important;
          --adw-accent-orange: #${c.base09} !important;
          --adw-accent-red: #${c.base08} !important;
          --adw-accent-pink: #${c.base0E} !important;
          --adw-accent-purple: #${c.base0E} !important;
          --adw-accent-slate: #${c.base03} !important;
        }
      '';
  };
}
