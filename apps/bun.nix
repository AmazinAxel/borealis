{ pkgs, ... }: {
  environment.systemPackages = [ pkgs.bun ]; # ~/.bun is only the install cache: not persisted
}
