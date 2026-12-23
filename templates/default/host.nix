{
  borealis.user = "me";
  # the account starts locked (borealis sets initialHashedPassword = "!"): without one of these a fresh host has no
  # password login at all (console, greeter, sudo). Set a hash (mkpasswd) before the first boot, or a hashedPasswordFile
  users.users.me.initialHashedPassword = "!"; # replace with the output of `mkpasswd`
  networking.hostName = "nixos";
  time.timeZone = "UTC";
  programs.git.config.user = { name = "Me"; email = "me@example.com"; };

  home-manager.users.me.programs.flurry.settings.sideview.plan = "https://example.com";
}
