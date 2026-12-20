# nixpkgs' XFS module (tasks/filesystems/xfs.nix) with only the xfsprogs tools in use: the rest (xfs_scrub_all and
# xfs_protofile in Python, xfs_scrub with ICU) is ~180 MB
{ borealis, config, lib, pkgs, ... }:
let
  # copying files: no need to run under emulation; an x86_64 host reuses its own pkgs, no second nixpkgs eval
  native = if pkgs.stdenv.buildPlatform.system == "x86_64-linux" then pkgs else borealis.nixpkgs.legacyPackages.x86_64-linux;
  tools = [ "fsck.xfs" "mkfs.xfs" "xfs_repair" "xfs_growfs" "xfs_info" "xfs_quota" "xfs_db" "xfs_io" "xfs_admin"
    "xfs_freeze" "xfs_spaceman" "xfs_metadump" "xfs_mdrestore" ];
  xfsprogs = native.runCommand "xfsprogs-slim-${pkgs.xfsprogs.version}" { } ''
    mkdir -p $out/bin
    for t in ${toString tools}; do cp -P ${pkgs.xfsprogs.bin}/bin/$t $out/bin/; done
    # the scripts (xfs_info, xfs_admin, ...) call the others by store path
    for f in $out/bin/*; do
      if [ ! -L $f ] && head -c 2 $f | grep -q '#!'; then sed -i "s|${pkgs.xfsprogs.bin}|$out|g" $f; fi
    done
    if grep -c ${pkgs.xfsprogs.bin} $out/bin/*; then echo "still refers to the full xfsprogs" >&2; exit 1; fi
  '';
  inInitrd = config.boot.initrd.supportedFilesystems.xfs or false;
in
{
  disabledModules = [ "tasks/filesystems/xfs.nix" ];
  config = lib.mkIf (config.boot.supportedFilesystems.xfs or false) {
    system.fsPackages = [ xfsprogs ];
    boot.initrd.availableKernelModules = lib.mkIf inInitrd [ "xfs" "crc32c" ];
    boot.initrd.systemd.initrdBin = lib.mkIf inInitrd [ xfsprogs ];
  };
}
