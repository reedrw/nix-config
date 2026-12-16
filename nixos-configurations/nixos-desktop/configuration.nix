{ inputs, config, ... }:

{
  imports = [
    ./hardware-configuration.nix
    "${inputs.nixos-hardware}/common/cpu/amd"
    "${inputs.nixos-hardware}/common/pc/ssd"
    {
      services.jellyfin = {
        enable = true;
        user = "reed";
        group = "users";
        openFirewall = true;
      };

      custom.persistence.directories = [
        "/var/lib/jellyfin"
      ];
    }
  ];

  networking.hostName = "nixos-desktop";
  nixpkgs.hostPlatform = "x86_64-linux";

  custom = {
    display.verticalResolution = 1260;
    persistDir = "/var/persist";
    copyPersistPaths = true;
    prevDir = "/var/prev";
    boot = {
      efi.bootloader = "systemd-boot";
      keyfile-unlock = {
        enable = true;
        device = "enc";
        keyFile = "/dev/disk/by-id/usb-SanDisk_Cruzer_Glide_4C530001240706109524-0:0-part2";
      };
      wipe.enable = true;
      efi.enable = true;
    };
  };

  programs.persist-path-manager.enable = false;

  services = {
    lvm.boot.thin.enable = true;
    btrfs.autoScrub = {
      enable = true;
      interval = "weekly";
    };
    xserver.videoDrivers = [ "amdgpu" ];
  };

  users = {
    mutableUsers = false;
    users.reed.hashedPasswordFile = "${config.custom.persistDir}/secrets/reed-passwordFile";
  };

  custom.steam = {
    enable = true;
    mullvad-exclude = true;
  };

  custom.snapper = {
    enable = true;
    allowedUsers = [ "reed" ];
  };

  boot = {
    loader = {
      systemd-boot.memtest86.enable = true;
      timeout = 1;
    };
    extraModprobeConfig = "options mt7921e disable_aspm=1";
    initrd.luks.devices."enc".crypttabExtraOpts = [ "tries=0" ];
  };
  networking.networkmanager.wifi.powersave = false;

  time.timeZone = "America/New_York";

  nix.settings.cores = 16;

  programs.droidcam.enable = true;

  system.stateVersion = "22.11";
}
