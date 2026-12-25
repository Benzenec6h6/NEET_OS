{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.boot.supportedFilesystems."fuse.mergerfs";
  cfgInitrd = config.boot.initrd.supportedFilesystems."fuse.mergerfs";
in {
  options = {
    boot.initrd.supportedFilesystems."fuse.mergerfs" = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable mergerfs within the initrd";
      };
      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [pkgs.pkgsStatic.mergerfs];
        description = "List of mergerfs packages used within initrd (the static-linked version is used by default)";
      };
    };

    boot.supportedFilesystems."fuse.mergerfs" = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable mergerfs on the system";
      };
      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [pkgs.mergerfs];
        description = "List of mergerfs packages to be installed on the system";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      # mergerfs を使うなら必然的に fuse も有効化
      boot.supportedFilesystems.fuse.enable = true;
      environment.systemPackages = cfg.packages;
    })

    (lib.mkIf cfgInitrd.enable {
      boot.initrd.supportedFilesystems.fuse.enable = true;
    })
  ];
}
