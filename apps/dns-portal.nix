# Strict DNS-over-TLS for a host that roams, and a way through captive portals
{ config, pkgs, ... }: let
  probe = "http://detectportal.firefox.com/success.txt"; # answers "success"; a captive network answers with its login page instead
  curl = "${pkgs.curl}/bin/curl";
in {
  # DNS-over-TLS with the certificate checked: opportunistic lets anyone on a cafe's wifi downgrade it to plain DNS. A
  # captive portal that blocks port 853 leaves no DNS until you log in: `dns-portal` uses the network's own resolver, in
  # the clear, and opens the login page. Strict DNS is back as soon as it works again, after 15 minutes at the latest, or
  # with `dns-portal off`. Until then whoever runs the wifi sees (and can forge) every name this host looks up
  services.resolved.settings.Resolve.DNSOverTLS = "yes";
  environment.etc."fish/functions/dns-portal.fish".text = ''
    function dns-portal -d "captive portal: open the login page, with the network's own DNS until you're through (or `dns-portal off`)"
      if test "$argv[1]" = off
        sudo systemctl stop dns-portal.service
        return
      end
      sudo systemctl restart dns-portal.service; or return
      set -l opened
      while systemctl -q is-active dns-portal.service
        set -l got (${curl} -s -m 5 --max-filesize 1M -w '\n%{redirect_url}' ${probe})
        if test "$got[1]" = success
          # the service sees it too, unless strict DNS can't work here
          for i in (seq 8); systemctl -q is-active dns-portal.service; or break; sleep 1; end
          if systemctl -q is-active dns-portal.service
            echo "You're online, but this network blocks encrypted DNS: its own stays in use for 15 minutes, or until `dns-portal off`."
            return
          end
        else if test -z "$opened"
          # the login page's own address where there is one (the browser asks before a plain HTTP page), only if it's a web address
          set opened ${probe}
          string match -qr '^https?://[^\s"\'<>\\\\]+$' -- "$got[-1]"; and set opened $got[-1]
          xdg-open $opened &>/dev/null &
          disown
          echo "Log in on the page that opens. Strict DNS comes back once you're through."
        end
        sleep 1
      end
      if systemctl -q is-failed dns-portal.service
        echo "15 minutes are up: strict DNS is back. Not through yet? Run dns-portal again."
        return 1
      end
      echo "Strict DNS is back."
    end
  '';
  systemd.services.dns-portal = {
    description = "The network's own DNS until you're through its captive portal";
    serviceConfig = {
      # +: as root; what talks to the network runs as nobody in particular
      ExecStartPre = "+${pkgs.writeShellScript "dns-portal-on" ''
        mkdir -p /run/systemd/resolved.conf.d
        {
          printf '[Resolve]\nDNSOverTLS=opportunistic\n'
          # what DHCP handed out: a login page's name often exists only there, and some portals let nothing else answer
          dns=$(${config.systemd.package}/bin/resolvectl dns | ${pkgs.gnused}/bin/sed -n 's/^Link [^:]*://p' | ${pkgs.gnugrep}/bin/grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | tr '\n' ' ')
          [ -z "$dns" ] || printf 'DNS=\nDNS=%s\n' "$dns"
        } > /run/systemd/resolved.conf.d/portal.conf
        systemctl restart systemd-resolved
      ''}";
      # through: the probe comes back untouched and the strict resolver shakes hands
      ExecStart = pkgs.writeShellScript "dns-portal-wait" ''
        end=$((SECONDS + 900))
        while ((SECONDS < end)); do
          if [ "$(${curl} -s -m 5 ${probe})" = success ] \
            && [[ $(${curl} -s -m 5 --no-alpn -o /dev/null -w '%{time_appconnect}' https://1.1.1.1:853/) =~ [1-9] ]]; then
            exit 0
          fi
          sleep 2
        done
        exit 1
      '';
      ExecStopPost = "+${pkgs.writeShellScript "dns-portal-off" ''
        rm -f /run/systemd/resolved.conf.d/portal.conf
        systemctl restart systemd-resolved
      ''}";
      DynamicUser = true;
      NoNewPrivileges = true; ProtectHome = true; PrivateDevices = true; ProtectProc = "invisible"; CapabilityBoundingSet = [ "" ];
      ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true; ProtectClock = true;
      ProtectHostname = true; RestrictNamespaces = true; RestrictRealtime = true; LockPersonality = true; MemoryDenyWriteExecute = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ]; SystemCallArchitectures = "native"; SystemCallFilter = [ "@system-service" ];
    };
  };
}
