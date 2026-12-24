{ pkgs, ... }:

{
  programs.fuse.userAllowOther = true;

  environment.systemPackages = [
    pkgs.adbfs-rootless
  ];

  # programs.fuse only wraps fuse3's fusermount3, but adbfs is linked against
  # libfuse2, which execs fusermount from FUSERMOUNT_DIR (/run/wrappers/bin).
  security.wrappers.fusermount = {
    source = "${pkgs.fuse2}/bin/fusermount";
    owner = "root";
    group = "root";
    setuid = true;
  };

  systemd.tmpfiles.rules = [
    "d /run/media/android 0755 adb adb -"
  ];

  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", TAG+="systemd", ENV{ID_USB_INTERFACES}=="*:ff4201:*", ENV{SYSTEMD_WANTS}+="adbfs-mount.service"
  '';

  systemd.services.adbfs-mount = {
    description = "Mount Android device via adbfs";
    after = [ "adb-daemon.service" ];
    path = with pkgs; [ adbfs-rootless android-tools fuse2 ];
    serviceConfig = {
      Type = "simple";
      User = "adb";
      ExecStart = "${pkgs.adbfs-rootless}/bin/adbfs /run/media/android -f -o allow_other,auto_unmount";
      Restart = "no";
    };
  };

}
