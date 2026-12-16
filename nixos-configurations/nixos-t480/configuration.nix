# Edit this configuration file to define what should be installed on
# your system.  Help is available in the configuration.nix(5) man page
# and in the NixOS manual (accessible by running 'nixos-help').

{ inputs, pkgs, lib, config, ... }:
{
  imports = [
    ./hardware-configuration.nix
    "${inputs.nixos-hardware}/lenovo/thinkpad/t480"
  ];

  networking.hostName = "nixos-t480";

  time.timeZone = "America/New_York";

  custom.display.verticalResolution = 1280;

  users = {
    mutableUsers = false;
    users.reed.hashedPasswordFile = "${config.custom.persistDir}/secrets/reed-passwordFile";
  };

  hardware = {
    graphics = {
      extraPackages = with pkgs; [
        intel-media-driver
        libva-vdpau-driver
        libvdpau-va-gl
      ];
    };
    trackpoint = {
      enable = true;
      sensitivity = 255;
      speed = 255;
    };
    acpilight.enable = true;
  };

  programs.persist-path-manager.enable = false;

  custom = {
    copyPersistPaths = true;
    persistDir = "/var/persist";
    prevDir = "/var/prev";
    steam = {
      enable = true;
      mullvad-exclude = false;
    };
    boot = {
      keyfile-unlock = {
        enable = true;
        device = "enc";
        keyFile = "/dev/disk/by-id/usb-SanDisk_Cruzer_Glide_4C530001240706109524-0:0-part2";
      };
      wipe.enable = true;
      efi.enable = true;
    };
    snapper = {
      enable = true;
      allowedUsers = [ "reed" ];
    };
  };

  services.autossh.sessions = lib.optionals config.services.tailscale.enable [{
    extraArguments = "-NL 8181:localhost:8181 nixos-desktop";
    name = "qbittorent";
    user = "reed";
  }];

  services = {
    btrfs.autoScrub.enable = true;
    libinput = {
      enable = true;
      mouse = {
        accelProfile = "flat";
        accelSpeed = "10";
      };
    };
    xserver.displayManager.sessionCommands = ''
      xinput set-prop "TPPS/2 IBM TrackPoint" "libinput Accel Speed" 1
    '';
  };

  programs.droidcam.enable = true;

  environment.systemPackages = with pkgs; [ acpi ];

  boot.initrd.luks.devices."enc".crypttabExtraOpts = [ "tries=0" ];

  system.stateVersion = "21.05";
}
