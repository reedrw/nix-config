{ pkgs, ... }:

{
  hardware.logitech.wireless.enable = true;

  programs.solaar.enable = true;

  services.ratbagd.enable = true;

  environment.systemPackages = with pkgs; [
    piper
  ];
}
