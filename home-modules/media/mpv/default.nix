{ pkgs, util, config, osConfig, ... }:

let
  sources = (util.importFlake ./plugins).inputs;

  mkPlugin = path: let
    name = builtins.baseNameOf path;
  in pkgs.runCommand name {
    passthru.scriptName = name;
  } ''
    mkdir -p $out/share/mpv/scripts
    cp ${path} $out/share/mpv/scripts/${name}
  '';
in
{
  programs.mpv = {
    enable = true;
    package = pkgs.mpv.override {
      scripts = with pkgs.mpvScripts; [
        (mkPlugin "${sources.mpv-scripts}/clipshot.lua")
        (mkPlugin "${sources.vanilla-osc}/player/lua/osc.lua")
        mpris
        mpv-webm
        thumbfast
      ];
    };
    config = {
      profile = "high-quality";
      scale = "ewa_lanczossharp";
      cscale = "ewa_lanczossharp";
      osc = "no";
      volume = 70;
      screenshot-directory = "~/";
    };
    bindings = {
      WHEEL_LEFT = "add volume -2";
      WHEEL_RIGHT = "add volume 2";
    };
  };

  services.jellyfin-mpv-shim = {
    enable = osConfig.services.jellyfin.enable;
    mpvConfig = config.programs.mpv.config;
    mpvBindings = config.programs.mpv.bindings;
    settings = {
      mpv_ext = true;
      mpv_ext_path = "${config.programs.mpv.package}/bin/mpv";
      enable_gui = false;
      mpv_ext_start = true;
    };
  };

  systemd.user.services.jellyfin-mpv-shim.Service = {
    ExecSearchPath = "${pkgs.coreutils}/bin";
    ExecStartPre = "sleep 5";
  };

  custom.persistence.directories = [ ".config/jellyfin-mpv-shim" ];
}
