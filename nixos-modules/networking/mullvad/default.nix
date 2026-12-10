{ config, lib, pkgs, ... }:
let
  mullvadEnabled = config.services.mullvad-vpn.enable;
in
{
  services.mullvad-vpn = {
    enable = lib.mkDefault true;
    gui.enable = true;

  # mullvad-vpn currently repackages a prebuilt .deb (built without
  # --features cgroup2), so the daemon falls back to mounting a cgroupv1
  # net_cls controller for split-tunneling. That hybrid /proc/<pid>/cgroup
  # breaks polkit's parser — see pkgs/patches/polkit/INVESTIGATION.md.
  #
  # Once https://github.com/NixOS/nixpkgs/issues/521059 lands (mullvad-vpn
  # built from source), uncomment the override below to enable cgroupv2
  # split-tunneling and drop polkit/cgroup-hybrid-parse.patch
  # (plus the corresponding lines in nixos-modules/core/run0/default.nix).
  #
  # package = pkgs.mullvad-vpn.overrideAttrs (old: {
  #   cargoBuildFeatures = (old.cargoBuildFeatures or [ ]) ++ [
  #     "mullvad-daemon/cgroup2"
  #     "mullvad-exclude/cgroup2"
  #   ];
  # });
  };

  environment.systemPackages = [ (pkgs.aliasToPackage {
    mullvad-gui = "mullvad-vpn";
  }) ];

  systemd.services = {
    mullvad-daemon = {
      # NOTE: do NOT add tailscaled.service to this list. The mullvad-vpn module
      # sets Before=network-online.target on mullvad-daemon, and the tailscale
      # module sets After=network-online.target on tailscaled — adding tailscaled
      # here creates the ordering cycle mullvad → tailscaled → network-online →
      # mullvad, so systemd deletes the tailscaled start job (tailscaled never
      # starts) and the postStart split-tunnel call fails, restart-looping the
      # daemon. Split-tunnel registration lives in mullvad-split-tunnel.service
      # below instead — it can't live here either, because ExecStartPost blocks
      # mullvad-daemon's activation, which blocks network-online.target, which
      # tailscaled waits on: a postStart wait-for-tailscaled would deadlock
      # (bounded only by its timeout) and never see the pid.
      after = [
        "nix-daemon.service"
      ];
      preStart = ''
        sleep 5
      '';
      postStart = let
        mullvad = "${config.services.mullvad-vpn.package}/bin/mullvad";
      in ''
        set -x
        while ! ${mullvad} status >/dev/null; do sleep 1; done
        ${mullvad} lan set allow
        ${mullvad} auto-connect set on
        set +x
      '';
    };

    # Register split-tunnel exclusions (processes that bypass the VPN tunnel).
    # A separate oneshot so it can be ordered after BOTH mullvad-daemon and
    # tailscaled without re-introducing the ordering cycle described above:
    # this unit has no Before=network-online edge, only afters.
    mullvad-split-tunnel = {
      after = [ "mullvad-daemon.service" ]
        ++ lib.optionals config.services.tailscale.enable [ "tailscaled.service" ]
        ++ lib.optionals config.services.openssh.enable [ "sshd.service" ];
      # mullvad-daemon is wantedBy multi-user.target anyway; `wants` only
      # guards against it being disabled, not ordering.
      wants = [ "mullvad-daemon.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.procps ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Tailscale's own start (after network-online) may trail ours by a few
        # seconds when this unit is pulled in early; retry briefly.
        Restart = "on-failure";
        RestartSec = 5;
        StartLimitBurst = 12;
        StartLimitIntervalSec = 120;
      };
      script = let
        mullvad = "${config.services.mullvad-vpn.package}/bin/mullvad";
        # pidof may return nothing (or several pids); an empty arg makes
        # `mullvad split-tunnel add` exit 2 and fail the whole unit.
        addExcluded = name: ''
          for pid in $(pidof ${name}); do
            ${mullvad} split-tunnel add "$pid" || true
          done
        '';
        register = lib.optionalString config.services.tailscale.enable
          (addExcluded "tailscaled")
          + lib.optionalString config.services.openssh.enable
            (addExcluded "sshd");
      in ''
        # Bail out quietly if mullvad-daemon is gone (it will restart us via
        # Restart=on-failure once it's back).
        while ! ${mullvad} status >/dev/null 2>&1; do sleep 1; done
        ${register}
      '';
    };

    # This is how I access mullvad in Firefox, allowing me to use the
    # foxyproxy extension to switch between mullvad and my normal
    # connection and set per-domain exclusion rules.
    autossh-mullvad-exclude-proxy = {
      after = [
        "sshd.service"
        "mullvad-daemon.service"
        "mullvad-split-tunnel.service"
      ];
    };
  };

  services.autossh.sessions = lib.optionals mullvadEnabled [{
    extraArguments = "-D 1337 -nNT localhost";
    name = "mullvad-exclude-proxy";
    user = "reed";
  }];

  # Tailscale's `ip mangle OUTPUT` rule clobbers mullvad's split-tunnel
  # ct mark (mole fwmark 0x6d6f6c65 collides with tailscale's 0x00ff0000
  # mask), which breaks mullvad-exclude. Restore it after tailscale runs.
  networking.nftables.tables.mullvadTailscaleFix = lib.mkIf config.services.tailscale.enable {
    enable = true;
    family = "inet";
    content = ''
      chain restoreExcludeCtMark {
        type filter hook output priority -100; policy accept;
        meta mark 0x6d6f6c65 ct mark set 0x00000f41;
      }
    '';
  };

  # polkit's get_cgroupid_for_pidfd assumes pure cgroupv2 in /proc/<pid>/cgroup.
  # mullvad-daemon (nixpkgs build) mounts a cgroupv1 net_cls controller for
  # split-tunneling because the upstream `cgroup2` Cargo feature flag isn't
  # enabled; that gives every process a hybrid /proc/<pid>/cgroup, the parser
  # picks the wrong line, and AUTH_ADMIN_KEEP never reuses a cached authz.
  # See pkgs/patches/polkit/INVESTIGATION.md for the full walkthrough.
  # This patch can be dropped once mullvad-vpn is built from source in nixpkgs
  # and we enable `cgroup2` on it — see pkgs/alias.nix and
  # https://github.com/NixOS/nixpkgs/issues/521059.
  security.polkit.package = if mullvadEnabled then pkgs.polkit.overrideAttrs (old: {
    patches = (old.patches or []) ++ [
      ./cgroup-hybrid-parse.patch
    ];
  }) else pkgs.polkit;

  custom.persistence.directories = [
    "/etc/mullvad-vpn"
  ];
}
