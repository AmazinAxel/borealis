{ pkgs, ... }: let
  nord = import ../nord.nix;
  # ANSI palette: shell, tmux, yazi and scripts use color names, so each theme's palette below is what they show
  nordColors = with nord; {
    regular0 = nord0; # Black
    regular1 = nord11; # Red
    regular2 = nord14; # Green
    regular3 = nord13; # Yellow
    regular4 = nord10; # Blue
    regular5 = nord15; # Magenta
    regular6 = nord9; # Cyan
    regular7 = nord6; # White
    bright0 = nord3; # dim text: comments, autosuggestions
    bright1 = nord12; # orange
    bright2 = nord14;
    bright3 = nord13;
    bright4 = nord10;
    bright5 = nord15;
    bright6 = nord8;
    bright7 = nord6;
  };
  # on Snow Storm: pale yellow/green/frost are ~1.5:1, so those take a darker step (as gnome-text-editor's Nord Light)
  lightColors = nordColors // (with nord; {
    regular2 = "6f8f57"; bright2 = "6f8f57"; # nord14 darkened
    regular3 = nord12; bright3 = nord12; # yellow → orange
    regular6 = nord10; bright6 = nord10; # frost → deep frost
    bright0 = "7b88a1"; # dim, still ~3.5:1 on nord6
    bright1 = "b46950"; # nord12 darkened
  });
in {
  programs.foot = {
    enable = true;
    server.enable = true;
    settings = {
      # foot's default, with notify-send by store path (libnotify isn't on PATH)
      desktop-notifications.command = "${pkgs.libnotify}/bin/notify-send --wait --app-name \${app-id} --icon \${app-id} --category \${category} --urgency \${urgency} --expire-time \${expire-time} --hint STRING:image-path:\${icon} --hint BOOLEAN:suppress-sound:\${muted} --hint STRING:sound-name:\${sound-name} --replace-id \${replace-id} \${action-argument} --print-id -- \${title} \${body}";
      main = {
        title = "Terminal";
        pad = "5x0 center"; # whole rows at scale 1 and 1.5 on 1080p; leftover split evenly
        font = "Iosevka Nerd Font Mono:size=12.5";
      };
      cursor = {
        style = "beam";
        unfocused-style = "unchanged";
        beam-thickness = 1;
      };
      security.osc52 = "copy-enabled"; # programs (ssh hosts, a cat'ed file) may set the clipboard, not read it back
      text-bindings."\\x1b\\x7f" = "Control+BackSpace"; # legacy ^H is indistinguishable from C-h in tmux
      tweak.delayed-render-lower = 0; # draw output immediately instead of batching

      colors-dark = nordColors // {
        alpha = 0.95;
        foreground = nord.nord4; # darkest white
        background = nordColors.regular0; # black
      };

      colors-light = lightColors // {
        alpha = 0.9;
        foreground = nordColors.regular0; # black
        background = nord.nord6; # Snow Storm
      };
    };
  };
}
