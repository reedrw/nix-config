{ pkgs, ... }:

let
  # The `adb tcpip` command restarts adbd on the device, causing the USB ADB
  # interface to remove+readd. That re-fires both ADD and REMOVE udev rules,
  # which we ignore for a few seconds after a successful prepare.
  recentlyRanTcpip = ''[ -s /run/adb-tcpip/last-tcpip ] && [ $(($(date +%s) - $(cat /run/adb-tcpip/last-tcpip))) -lt 5 ]'';
in
{
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", TAG+="systemd", ENV{ID_USB_INTERFACES}=="*:ff4201:*", ENV{SYSTEMD_WANTS}+="adb-tcpip-prepare.service"
    ACTION=="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_interface", ENV{INTERFACE}=="255/66/1", TAG+="systemd", RUN+="${pkgs.systemd}/bin/systemctl start adb-tcpip-fallback.service"
  '';

  systemd.services.adb-tcpip-prepare = {
    description = "Enable adb TCP/IP mode on newly plugged-in device";
    after = [ "adb-daemon.service" ];
    requires = [ "adb-daemon.service" ];
    before = [
      "scrcpy-audio.service"
      "adbfs-mount.service"
    ];
    path = with pkgs; [ android-tools gawk coreutils ];
    serviceConfig = {
      Type = "oneshot";
      User = "adb";
      RuntimeDirectory = "adb-tcpip";
      RuntimeDirectoryPreserve = "yes";
      # Runs only after a successful `adb tcpip` switch: stop services bound
      # to the previous transport and restart them over TCP. Deliberately NOT
      # an ExecStartPre — a pre-stop here would cancel the start jobs udev
      # just queued for these units in the same transaction, deadlocking
      # plug-in whenever prepare fails (e.g. device has no route).
      ExecStartPost = "+${pkgs.writeShellScript "adb-tcpip-activate" ''
        systemctl stop scrcpy-audio.service adbfs-mount.service
        systemctl start --no-block scrcpy-audio.service adbfs-mount.service
      ''}";
      ExecStart = pkgs.writeShellScript "adb-tcpip-prepare" ''
        set -eu
        if ${recentlyRanTcpip}; then
          echo "tcpip ran recently; skipping (likely adbd-restart re-trigger)" >&2
          exit 0
        fi
        adb disconnect || true
        if ! timeout 30 adb wait-for-usb-device; then
          echo "no USB device appeared within 30s" >&2
          exit 1
        fi
        ip=$(adb -d shell "ip route get 1.1.1.1 2>/dev/null" \
          | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit }}' \
          | tr -d '\r\n')
        if [ -z "$ip" ]; then
          # No service stops here: the udev-wanted start jobs for
          # scrcpy-audio/adbfs-mount proceed once we exit, starting them
          # over plain USB.
          echo "could not determine device IP (no Wi-Fi/cellular?); staying on USB" >&2
          exit 1
        fi
        echo "$ip" > /run/adb-tcpip/ip
        # Mark before tcpip so the transient USB drop it causes is debounced
        # by anything that reads /run/adb-tcpip/last-tcpip.
        date +%s > /run/adb-tcpip/last-tcpip
        adb tcpip 5555
        n=0
        until adb -d wait-for-device 2>/dev/null; do
          n=$((n + 1))
          if [ $n -gt 10 ]; then
            echo "USB transport did not return after tcpip" >&2
            exit 1
          fi
          sleep 1
        done
      '';
    };
  };

  systemd.services.adb-tcpip-fallback = {
    description = "Switch scrcpy/adbfs to adb TCP after USB unplug";
    after = [ "adb-daemon.service" ];
    requires = [ "adb-daemon.service" ];
    path = with pkgs; [ android-tools ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "adb-tcpip-fallback" ''
        set -u
        # Ignore transient USB drops caused by prepare's adb tcpip restart.
        if ${recentlyRanTcpip}; then
          echo "tcpip ran recently; skipping fallback for transient USB drop" >&2
          exit 0
        fi

        if [ ! -f /run/adb-tcpip/ip ]; then
          echo "no IP captured at last plug-in; cannot fall back to TCP" >&2
          exit 0
        fi
        ip=$(cat /run/adb-tcpip/ip)

        systemctl stop scrcpy-audio.service adbfs-mount.service

        adb connect "$ip:5555"

        n=0
        until adb -e get-state 2>/dev/null | grep -q "^device$"; do
          n=$((n + 1))
          if [ $n -gt 10 ]; then
            echo "TCP transport did not come up at $ip:5555" >&2
            exit 1
          fi
          sleep 1
        done

        systemctl start --no-block scrcpy-audio.service adbfs-mount.service
      '';
    };
  };
}
