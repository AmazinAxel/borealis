{ borealis, config, pkgs, lib, ... }: let
  inherit (config.borealis) user;
  # helix master fetches every grammar at eval (~13s for all ~300), so only languages in use
  grammars = [
    "bash" "c" "cpp" "comment" "css" "csv" "devicetree" "diff" "dockerfile" "fish" "git-config" "git-rebase"
    "gitattributes" "gitcommit" "gitignore" "go" "go-format-string" "gomod" "gotmpl" "gowork" "groovy" "hosts" "html"
    "ini" "java" "javascript" "jq" "jsdoc" "json" "json5" "just" "kdl" "kotlin" "log" "lua" "make" "markdown"
    "markdown_inline" "nix" "passwd" "properties" "proto" "python" "regex" "rust" "rust-format-args" "scss" "sql"
    "ssh_client_config" "sway" "toml" "tsx" "typescript" "xml" "yaml"
  ];
  # aarch64: nixpkgs helix from the cache (no emulated rust compile); x86: master, built on the build host
  helixPkg = if pkgs.stdenv.hostPlatform.isAarch64 then pkgs.helix
    else borealis.helix.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
      includeGrammarIf = g: builtins.elem g.name grammars;
    };
  # helix pastes a file's name into a shell command as is and has no way to quote it, so a name could run commands. The
  # shortcuts below say ":<word> <name>" instead: here the name is one argument, whatever is in it; all else goes to fish
  shell = pkgs.writeShellScript "helix-shell" ''
    f=''${1#* }
    case $1 in
      ":rm "*) exec rm -- "$f" ;;
      ":copy-here "*) cp -- "$f" ./; echo "./''${f##*/}" ;;
      ":diff "*)
        git --literal-pathspecs diff -U99999 HEAD -- "$f" | sed '1,/^@@/d' > "$XDG_RUNTIME_DIR/hx-diff-show.diff"
        echo "$XDG_RUNTIME_DIR/hx-diff-show.diff" ;;
      *) exec fish -c "$1" ;;
    esac
  '';
  file = if pkgs.stdenv.hostPlatform.isAarch64 then "%{buffer_name}" else "%{file_path_absolute}"; # 25.07 has no absolute one; the other says ~/ for the home
in {
  programs.git.config.core.editor = "hx";
  environment.sessionVariables.EDITOR = "hx"; # session, not only shells: foot's server and the file chooser portal are user services, and yazi in them fell back to vi
  environment.persistence."/persist".users.${user}.directories = [ ".local/share/helix/workspace_trust" ]; # trust grants survive reboots
  programs.fish.shellFunctions.h.body = "__cdp_arg $argv[1]; or return; hx .";
  environment.systemPackages = [ helixPkg # root too (root yazi, sudo -i): HM's is only on the user's PATH
    (pkgs.writeTextDir "share/fish/vendor_completions.d/h.fish" ''complete -c h -f -a "(__proj_dirs)"'') ]; # loaded on first tab, not every shell start

  home-manager.users.${user} = {
    programs = {
      helix = {
        enable = true;
        package = helixPkg;
        extraPackages = with pkgs; [
          marksman # markdown
          harper # grammar checker
          prettier # formatter
          typescript-language-server
          vscode-langservers-extracted
        ];
        settings = {
          theme = {
            light = "iceberg-light";
            dark = "nord-night";
          };

          editor = {
            middle-click-paste = false;
            scroll-lines = 10; # mouse scroll
            shell = [ "${shell}" ];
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
              display-messages = false;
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
              git-global = false;
              git-exclude = false;
              ignore = false;
            };
            search.smart-case = false; # do NOT be case sensitive no matter what

            indent-guides.render = true;
            soft-wrap.enable = true;
          };
          keys = let
            keybinds = {
              C-z = "undo"; # control+Z
              C-S-z = "redo"; # control+shift+Z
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
              space.x = [ ":sh :rm ${file}" ":buffer-close!" ];
              space.o = ":open %sh{:copy-here ${file}}";
              C-g = [ ":write-all" ":insert-output gitui >/dev/tty" ":redraw" ":reload-all" ]; # gitui
              space.D = [ ":vsplit %sh{:diff ${file}}" ":reload" ]; # reload: the last diff may still be open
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
      "text/css"
      "text/x-scss"
      "text/x-java"
      "text/x-kotlin"
      "text/x-groovy"
      "text/x-patch"
      "text/x-makefile"
      "application/xml"
      "application/sql"
      "application/x-zerosize" # empty file
      "application/octet-stream" # unknown fallback
    ] (_: "Helix.desktop");
  };
}
