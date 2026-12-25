{ config, pkgs, lib, ... }: {
  # programs.kdeconnect minus its global firewall ranges: kde connect ports on the mesh only
  # patched: a paired device's file name loses its folders (upstream joins it as sent, so a hacked phone could write anywhere in the home)
  environment.systemPackages = [ (pkgs.valent.overrideAttrs (o: { postPatch = (o.postPatch or "") + ''
    substituteInPlace src/plugins/share/valent-share-plugin.c --replace-fail 'return valent_get_user_file (download_folder, filename, unique);' \
      '{ g_autofree char *base = g_path_get_basename (filename); return valent_get_user_file (download_folder, base, unique); }'
    substituteInPlace src/libvalent/core/valent-context.c --replace-fail 'return g_file_get_child (context->cache, filename);' \
      '{ g_autofree char *base = g_path_get_basename (filename); return g_file_get_child (context->cache, base); }'
  ''; })) ];
  networking.firewall.interfaces = lib.genAttrs (lib.intersectLists [ "wg0" ] config.borealis.meshInterfaces) (_: rec { # wg0 only: on wg1 the hub can forge a peer address
    allowedTCPPortRanges = [{ from = 1714; to = 1764; }];
    allowedUDPPortRanges = allowedTCPPortRanges;
  });
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".config/valent"; mode = "0700"; } ]; # pairing keys
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.config/valent 0700 - - -" ]; # impermanence mode only applies on creation
  home-manager.users.${config.borealis.user}.wayland.windowManager.sway.config.window.commands = [{
    criteria.app_id = "ca.andyholmes.Valent"; # device panel + sms window
    command = "floating enable";
  }];
}
