# pass-sync: verified pull of the pass store from a remote that may be untrusted (see pass-sync.sh)
{ config, lib, pkgs, ... }: let
  signers = config.borealis.passSync.signers;
in {
  options.borealis.passSync.signers = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = ''
      GPG keys whose signatures the pass store must carry: 40-hex upper-case primary fingerprints (`gpg --fingerprint`).
      pass-sync pulls only commits signed by one of them and pass encrypts only to a .gpg-id they signed. Empty:
      pass-sync refuses to pull. After first setting it, once per host: `pass init (cat ~/.password-store/.gpg-id)`
      (signs .gpg-id; until then pass can't encrypt, show still works).
    '';
  };
  config = {
    environment.systemPackages = [
      (pkgs.writeShellApplication { name = "pass-sync"; text = "signers='${toString signers}'\n" + builtins.readFile ./pass-sync.sh; })
    ];
    environment.sessionVariables = lib.mkIf (signers != [ ]) { PASSWORD_STORE_SIGNING_KEY = toString signers; };
    assertions = [{
      assertion = lib.all (f: builtins.match "[0-9A-F]{40}" f != null) signers;
      message = "borealis.passSync.signers: 40-hex upper-case fingerprints (pass ignores any other form)";
    }];
  };
}
