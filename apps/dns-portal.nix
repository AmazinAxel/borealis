# Strict DNS-over-TLS for a host that roams, and a way through captive portals
{ pkgs, ... }: {
  # DNS-over-TLS with the certificate checked: opportunistic lets anyone on a cafe's wifi downgrade it to plain DNS. A
  # captive portal that blocks port 853 leaves no DNS until you log in: `dns-portal` relaxes it for 15 minutes, or until
  # `dns-portal off`, as a runtime drop-in
  services.resolved.settings.Resolve.DNSOverTLS = "yes";
  environment.etc."fish/functions/dns-portal.fish".text = ''
    function dns-portal -d "captive portal: opportunistic DNS-over-TLS for 15 minutes, or until `dns-portal off`"
      if test "$argv[1]" = off
        sudo systemctl stop dns-portal.service
      else
        sudo systemctl restart dns-portal.service
      end
    end
  '';
  systemd.services.dns-portal = {
    description = "Opportunistic DNS-over-TLS for a captive portal";
    serviceConfig = {
      ExecStartPre = pkgs.writeShellScript "dns-portal-on" ''
        mkdir -p /run/systemd/resolved.conf.d
        printf '[Resolve]\nDNSOverTLS=opportunistic\n' > /run/systemd/resolved.conf.d/portal.conf
        systemctl restart systemd-resolved
      '';
      ExecStart = "${pkgs.coreutils}/bin/sleep 15m";
      ExecStopPost = pkgs.writeShellScript "dns-portal-off" ''
        rm -f /run/systemd/resolved.conf.d/portal.conf
        systemctl restart systemd-resolved
      '';
    };
  };
}
