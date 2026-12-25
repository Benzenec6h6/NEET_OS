{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.boot.supportedFilesystems.fuse;
  cfgInitrd = config.boot.initrd.supportedFilesystems.fuse;
in {
  options = {
    # Stage 1 (initrd) 用の FUSE 設定
    boot.initrd.supportedFilesystems.fuse = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable FUSE inside initrd";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "FUSE-related packages to include in initrd";
      };
    };

    # Stage 2 (実行時) 用の FUSE 設定
    boot.supportedFilesystems.fuse = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable FUSE on the system";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [pkgs.fuse3];
        description = "FUSE-related packages to include on the system";
      };
    };
  };

  config = lib.mkMerge [
    # ==============================================================
    # Stage 2 (実行時) の設定
    # ==============================================================
    (lib.mkIf cfg.enable {
      # 1. カーネルモジュールのロード
      boot.kernelModules = ["fuse"];

      # 2. ツール群 (mount.fuse3 等) を PATH に追加
      environment.systemPackages = cfg.packages;

      # 3. /run/wrappers/bin に setuid(root) で配置 (inieet の wrappers.rs 連携)
      neet.security.wrappers = {
        fusermount3 = {
          source = "${lib.getBin pkgs.fuse3}/bin/fusermount3";
          setuid = true;
          owner = "root";
          group = "root";
        };
      };

      # 4. デバイスマネージャへのルール登録 (mdevd & gardendevd の双方をサポート)
      services.mdevd.rules = ''
        fuse 0:0 0666
      '';

      services.udev.extraRules = ''
        KERNEL=="fuse", MODE="0666"
      '';

      # 5. rclone や仮想ファイルシステムで非 root ユーザーが -o allow_other を使うために必須
      environment.etc."fuse.conf".text = ''
        user_allow_other
      '';
    })

    # ==============================================================
    # Stage 1 (initrd) の設定
    # ==============================================================
    (lib.mkIf cfgInitrd.enable {
      boot.initrd.availableKernelModules = ["fuse"];
      boot.initrd.supportedFilesystems.fuse.packages = [pkgs.pkgsStatic.fuse3];
    })
  ];
}
