{ borealis, config, pkgs, lib, ... }: let
  inherit (config.borealis) user;
  # helix master fetchTrees every grammar source at eval: all ~300 cost ~13s per eval, so only languages in use
  # (unlisted ones just lose highlighting). perl: breaks on glibc 2.44; metamath: git.sr.ht flaky
  grammars = [
    "bash" "c" "cpp" "comment" "css" "csv" "devicetree" "diff" "dockerfile" "fish" "git-config" "git-rebase"
    "gitattributes" "gitcommit" "gitignore" "go" "go-format-string" "gomod" "gotmpl" "gowork" "groovy" "hosts" "html"
    "ini" "java" "javascript" "jq" "jsdoc" "json" "json5" "just" "kdl" "kotlin" "log" "lua" "make" "markdown"
    "markdown_inline" "nix" "passwd" "properties" "proto" "python" "regex" "rust" "rust-format-args" "scss" "sql"
    "ssh_client_config" "sway" "toml" "tsx" "typescript" "xml" "yaml"
  ];
  # aarch64: nixpkgs helix from cache.nixos.org (no emulated rust compile); x86: master, built on the build host
  # (helix.cachix never matches: grammar override + our nixpkgs), so no cachix substituter: each miss costs a lookup
  helixPkg = if pkgs.stdenv.hostPlatform.isAarch64 then pkgs.helix
    else borealis.helix.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
      includeGrammarIf = g: builtins.elem g.name grammars;
    };
in {
  programs.git.config.core.editor = "hx";
  environment.variables.EDITOR = "hx"; # system level: HM session vars only reach fish through HM fish, which is off
  environment.persistence."/persist".users.${user}.directories = [ ".local/share/helix/workspace_trust" ]; # trust grants survive reboots
  programs.fish.shellFunctions.h.body = "__cdp_arg $argv[1]; or return; hx .";
  programs.fish.interactiveShellInit = ''complete -c h -f -a "(__proj_dirs)"'';

  home-manager.users.${user} = {
    programs = {
      helix = {
        enable = true;
        package = helixPkg;
        extraPackages = with pkgs; [
          marksman # markdown
          harper # grammar checker
          prettier # formatter
          typescript-language-server # some LSP stuff
          vscode-langservers-extracted # more lSP stuff
        ];
        settings = {
          theme = {
            light = "iceberg-light"; # tokoyonight_day catppuccin_latte solarized-light
            dark = "nord-night";
          };

          editor = {
            middle-click-paste = false;
            scroll-lines = 10; # mouse scroll
            shell = ["fish" "-c"]; # default is bash
            trim-final-newlines = true; # only trims extra newlines
            trim-trailing-whitespace = true;
            popup-border = "all";

            statusline = {
              left = [ "mode" "file-name" ];
              right = [ "read-only-indicator" "file-modification-indicator" "version-control" ];
            };

            # nothing auto-trusted: no language server, debug adapter, .helix/ config or repo-local git config in a
            # folder until it's trusted (one key in the prompt, or :workspace-trust); a workspace's own LSP binaries
            # (node_modules/typescript...) and .helix/languages.toml otherwise ran as soon as a file opened
            workspace-trust = { level = "none"; prompt = true; };

            lsp = {
              display-messages = false; # ??
              display-inlay-hints = true;
              inlay-hints-length-limit = 20;
            };
            inline-diagnostics = {
              cursor-line = "error";
              other-lines = "error";
            };
            end-of-line-diagnostics = "error";
            cursor-shape = {
              insert = "bar";
              select = "underline";
            };
            file-picker = {
              hidden = false; # show hidden files
              git-global = false; # not necessary, we dont modify this
              git-exclude = false; # ^
              ignore = false; # ^
            };
            search.smart-case = false; # do NOT be case sensitive no matter what

            indent-guides.render = true;
            soft-wrap.enable = true;
          };
          keys = let
            keybinds = {
              C-z = "undo"; # control+Z
              C-S-z = "redo"; # control+shift+Z
              A-tab = "goto_last_accessed_file"; # alt-tab, goto_last_modified_file
              C-tab = "buffer_picker"; # ctrl+tab
              S-tab = "unindent";
              tab = "indent";
              C-s = [ "normal_mode" ":write" ]; # ctrl+S save
              C-v = "paste_clipboard_before";
              C-r = [ ":reload" ]; # reload file
              C-q = [ ":quit" ]; # ctrl+Q quit
              C-left = "move_prev_word_start";
              C-right = "move_next_word_start";
            };
          in {
            normal = keybinds // {
              C-c = "yank_main_selection_to_clipboard";
              c = "toggle_comments";
              space.f = "file_picker_in_current_directory";
              space.F = "file_picker";
              space.m = "@:move <C-r>%<C-w>";
              space.b.n = "goto_next_change";
              space.b.N = "goto_prev_change";
              space.b.r = ":reset-diff-change";
              # helix pastes %{buffer_name} into the shell text as is (it has no quoting expansion): single quotes keep
              # spaces, ; $ | ` and globs literal; a name that itself holds a ' still breaks out
              space.x = [ ":sh rm -- '%{buffer_name}'"  ":buffer-close!" ];
              space.o = [ ":sh cp -- '%{buffer_name}' ./"  ":open %sh{basename -- '%{buffer_name}'}" ];
              C-g = [ ":write-all" ":insert-output gitui >/dev/tty" ":redraw" ":reload-all" ]; # gitui
              space.D = [
                ":sh git diff -U99999 HEAD -- '%{buffer_name}' | sed '1,/^@@/d' > /tmp/hx-diff-show.diff"
                ":vsplit /tmp/hx-diff-show.diff"
              ];
            };
            insert = keybinds // { tab = "insert_tab"; };
            select = keybinds // {
              C-left = "extend_prev_word_start";
              C-right = "extend_next_word_start";
              C-c = "yank_main_selection_to_clipboard";
              c = "toggle_comments";
            };
          };
        };

        languages = {
          language-server.harper-ls = {
            config.harper-ls.linters = {
              UseTitleCase = false;
              UseEllipsisCharacter = false;
              Excellent = false;
              LongSentences = false;
              DiscourseMarkers = false;
              SplitWords = false;
              ExpandMemoryShorthand = false;
              NumericRangeEnDash = false;
            };
          };
          language = [{
            name = "markdown";
            language-servers = [ "marksman" "harper-ls" ];
            auto-format = true;
            formatter = {
              command = "prettier";
              args = [ "--parser" "markdown" ];
            };
          }];
        };
      };
    };

    xdg.mimeApps.defaultApplications = lib.genAttrs [
      "text/plain"
      "text/markdown"
      "application/json"
      "application/yaml"
      "application/toml"
      "application/x-shellscript"
      "text/x-python"
      "text/javascript"
      "text/vnd.trolltech.linguist" # .ts
      "application/x-tiled-tsx" # .tsx
      "text/x-csrc"
      "text/x-c++src"
      "text/x-chdr"
      "text/x-c++hdr"
      "text/rust"
      "text/x-go"
      "text/x-lua"
      "text/x-log"
      "application/octet-stream" # unknown fallback
    ] (_: "Helix.desktop");
  };
}
