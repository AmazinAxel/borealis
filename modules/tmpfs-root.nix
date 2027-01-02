{ pkgs, lib, config, ... }: let
  inherit (config.borealis) user;
  persisted = config.environment.persistence."/persist";
in {
  # / is tmpfs, state lives on /persist (impermanence)
  options.borealis.persistKeep = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Paths relative to /persist that are read in place (not bind-mounted) and persist-prune must keep.";
  };

  config = {
    environment.systemPackages = [ (pkgs.writers.writeFishBin "persist-prune" ("set -g __pp_extra ${lib.escapeShellArgs config.borealis.persistKeep}\nset -g __pp_rm ${pkgs.coreutils}/bin/rm\n" + builtins.readFile ../scripts/persist-prune.fish)) ];

    fileSystems."/" = {
      device = "none";
      fsType = "tmpfs";
      options = [ "size=4G" "mode=755" ];
    };
    fileSystems."/nix" = {
      device = "/persist/nix";
      fsType = "none";
      options = [ "bind" "x-initrd.mount" ];
      neededForBoot = true;
      depends = [ "/persist" ];
    };

    # Host keys live in /persist directly. Persisting all of /etc/ssh instead mounts an empty directory over it on a
    # fresh install, hiding the sshd_config NixOS links there, and sshd fails to start.
    services.openssh.hostKeys = map (k: removeAttrs k [ "name" ] // { path = "/persist/etc/ssh/ssh_host_${k.name}_key"; }) [
      { name = "rsa"; type = "rsa"; bits = 4096; }
      { name = "ed25519"; type = "ed25519"; }
      { name = "mldsa44_ed25519"; type = "mldsa44-ed25519"; }
    ];

    # tmpfs /etc: keep the password files on /persist so uids and passwords survive reboot, and wait for those bind mounts.
    # passwd (chsh, usermod...) replaces the /etc symlink with a tmpfs file, which reboot loses: persist-passwd copies it back on change
    services.userborn.passwordFilesLocation = "/var/lib/nixos";
    systemd.paths.persist-passwd = {
      wantedBy = [ "paths.target" ];
      pathConfig.PathChanged = map (f: "/etc/${f}") [ "passwd" "group" "shadow" ];
    };
    services.journald.settings.Journal.Storage = lib.mkDefault "volatile"; # RAM only: no journal on /persist (SD wear)
    systemd.services = lib.genAttrs [ "userborn" "userborn-import-legacy" ] (_: {
      unitConfig.RequiresMountsFor = [ "/var/lib/nixos" "/var/lib/userborn" ];
    }) // {
      persist-passwd = {
        unitConfig.RequiresMountsFor = [ "/var/lib/nixos" ];
        serviceConfig = { # only reads /etc and writes /var/lib/nixos
          Type = "oneshot"; ProtectSystem = "strict"; ReadWritePaths = [ "/var/lib/nixos" ]; ProtectHome = true;
          PrivateTmp = true; PrivateDevices = true; PrivateNetwork = true; NoNewPrivileges = true; RestrictAddressFamilies = [ "AF_UNIX" ];
          ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true; ProtectClock = true;
          ProtectHostname = true; RestrictNamespaces = true; RestrictRealtime = true; RestrictSUIDSGID = true; LockPersonality = true;
          MemoryDenyWriteExecute = true; SystemCallArchitectures = "native"; SystemCallFilter = [ "@system-service" ];
          CapabilityBoundingSet = [ "CAP_DAC_OVERRIDE" "CAP_CHOWN" "CAP_FOWNER" ]; # cp -p of shadow (mode 0000)
        };
        script = ''
          for f in passwd group shadow; do
            [ -f /etc/$f ] && [ ! -L /etc/$f ] || continue # still the symlink: nothing to keep
            ${pkgs.diffutils}/bin/cmp -s /etc/$f /var/lib/nixos/$f && continue
            cp -p /etc/$f /var/lib/nixos/.$f.new && mv /var/lib/nixos/.$f.new /var/lib/nixos/$f
          done
        '';
      };
    };

    # fresh tmpfs home has no nix profile dir, so home-manager activation fails at boot ("Could not find suitable profile directory")
    # /root takes the mode impermanence created /persist/root with (0755)
    systemd.tmpfiles.rules = [ "z /persist/root 0700 root root -" "z /root 0700 root root -" ] ++ (let home = config.users.users.${user}.home; in
      # same for the home's copy: ProtectHome doesn't cover /persist, and a reflash makes it 0755
      [ "z /persist${home} 0700 ${user} ${config.users.users.${user}.group} -" ] ++
      map (d: "d ${home}/${d} 0755 ${user} ${config.users.users.${user}.group} -") [ ".local" ".local/share" ".local/state" ".local/state/nix" ".local/state/nix/profiles" ])
      # impermanence applies a directory's mode only when it creates it: every private one (mode = "0700") is put right at boot
      ++ map (d: "z ${d.persistentStoragePath}${d.dirPath} 0700 - - -")
        (lib.filter (d: d.mode == "0700") (persisted.directories ++ lib.concatMap (u: u.directories) (lib.attrValues persisted.users)));

    environment.persistence."/persist" = {
      enable = true;
      hideMounts = true;
      allowTrash = true;

      # System / machine state
      directories = [
        "/var/lib/nixos" # uid/gid map, userborn passwd/group/shadow
        "/var/lib/userborn" # else the legacy uid-map import reruns every boot
        "/root/.cache/nix" # flake cache
      ] # no /var/log/journal: journald is volatile (above)
        ++ lib.optional config.networking.wireless.iwd.enable "/var/lib/iwd"; # saved wifi networks
      files = [
        "/etc/machine-id" # stable id
      ];

      users.${user} = {
        # nix's fetch cache: flake inputs and helix's ~60 grammar repos aren't downloaded from GitHub again after every reboot (not on SD cards: Pis don't evaluate)
        directories = lib.optional pkgs.stdenv.hostPlatform.isx86_64 ".cache/nix";
        # ssh: only the keys and known_hosts, not a writable ~/.ssh (rc, config, authorized_keys dropped there stay on tmpfs).
        # Which keys: borealis.sshKeys (options.nix). known_hosts is a bind mount: `ssh-keygen -R` fails on it (it renames a
        # new file over it), so remove a stale host key by hand, writing in place (sed -i renames too): ssh-keygen -f copy, then cat it back
        files = map (file: { inherit file; parentDirectory.mode = "0700"; })
          ([ ".ssh/known_hosts" ] ++ lib.concatMap (k: [ ".ssh/${k}" ".ssh/${k}.pub" ]) config.borealis.sshKeys);
      };
    };
  };
}
