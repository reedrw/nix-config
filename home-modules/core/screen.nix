{ pkgs, config, ... }:

{
  home = {
    packages = [ pkgs.screen ];
    sessionVariables = {
      SCREENDIR = "${config.xdg.dataHome}/screen";
      SCREENRC = "${config.xdg.dataHome}/screen/.screenrc";
    };
  };

  xdg.dataFile."screen/.screenrc".text = ''
    truecolor on
  '';
}
