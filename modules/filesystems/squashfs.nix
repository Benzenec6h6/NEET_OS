{
  config,
  pkgs,
  lib,
  ...
}: {
  options = {
    # Stage 1 (initrd) 用
    boot.initrd.supportedFilesystems.squashfs = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable SquashFS inside initrd";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "SquashFS-related packages to include in initrd";
      };
    };

    # Stage 2 (実行時) 用
    boot.supportedFilesystems.squashfs = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable SquashFS on the system";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "SquashFS-related packages to include on the system";
      };
    };
  };

  config = lib.mkMerge [
    # Stage 2
    (lib.mkIf config.boot.supportedFilesystems.squashfs.enable {
      boot.kernelModules = ["squashfs" "loop"];
      boot.supportedFilesystems.squashfs.packages = [pkgs.squashfs-tools];
    })

    # Stage 1 (initrd)
    (lib.mkIf config.boot.initrd.supportedFilesystems.squashfs.enable {
      boot.initrd.availableKernelModules = [
        "squashfs"
        "loop" # ISO内のsquashfsファイルをループマウントするのに必須
      ];
      # 必要に応じて静的バイナリ（unsquashfs などでトラブルシュートする場合）
      boot.initrd.supportedFilesystems.squashfs.packages = [pkgs.pkgsStatic.squashfs-tools];
    })
  ];
}
