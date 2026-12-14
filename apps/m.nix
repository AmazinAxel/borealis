{ pkgs, ... }: {
  # m = monitor: single-file C replacement for btop, everything hardcoded; keys and layout rules in m.c's header
  environment.systemPackages = [
    (pkgs.runCommandCC "m" { } ''
      mkdir -p $out/bin
      $CC -std=gnu11 -O2 -Wall -Wextra -Wno-format-truncation -Werror -s -o $out/bin/m ${./m.c}
    '')
  ];
}
