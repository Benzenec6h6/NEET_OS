{
  config,
  pkgs,
  lib,
  ...
}: {
  options = {
    # Stage 1 (initrd) 用の vfat 設定
    boot.initrd.supportedFilesystems.vfat = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable vfat (FAT32) inside initrd";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "vfat-related packages to include in initrd";
      };
    };

    # Stage 2 (実行時) 用の vfat 設定
    boot.supportedFilesystems.vfat = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable vfat (FAT32) on the system";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "vfat-related packages to include on the system (e.g. dosfstools)";
      };
    };
  };

  config = lib.mkMerge [
    # --- Stage 2 (実行時) 側の有効化 ---
    (lib.mkIf config.boot.supportedFilesystems.vfat.enable {
      # FAT のファイル名処理には nls_cp437 等のコードページモジュールが必須
      boot.kernelModules = [
        "vfat"
        "fat"
        "nls_cp437"
        "nls_iso8859_1"
      ];
      # mkfs.vfat, fsck.vfat などの操作ツール
      boot.supportedFilesystems.vfat.packages = [pkgs.dosfstools];
    })

    # --- Stage 1 (initrd) 側の有効化 ---
    (lib.mkIf config.boot.initrd.supportedFilesystems.vfat.enable {
      boot.initrd.availableKernelModules = [
        "vfat"
        "fat"
        "nls_cp437"
        "nls_iso8859_1"
      ];
      boot.initrd.supportedFilesystems.vfat.packages = [pkgs.pkgsStatic.dosfstools];
    })
  ];
}
