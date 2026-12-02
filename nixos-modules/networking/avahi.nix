{ config, lib, ... }:

{
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    nssmdns6 = true;
    settings.server.deny-interfaces = [
      "lo"
      "docker*"
      "br-*"
      "veth*"
      "virbr*"
      "tailscale*"
      "wg-*"
      "vboxnet*"
      "vmnet*"
      "ve-*"
      "zt*"
    ];
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
      disable-user-service-publishing = false;
    };
  };

  services.resolved.settings.Resolve.MulticastDNS = "no";

  environment.etc."mdns.allow".text = "local\n";

  system.nssDatabases.hosts = lib.mkForce [
    "mymachines"
    "mdns [NOTFOUND=return]"
    "resolve [!UNAVAIL=return]"
    "files"
    "myhostname"
    "dns"
  ];

  systemd.services.avahi-daemon = lib.mkIf config.services.mullvad-vpn.enable {
    after = [ "mullvad-daemon.service" ];
  };
}
