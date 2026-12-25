{
  config,
  pkgs,
  lib,
  ...
}: {
  options = {
    # Stage 1 (initrd) 用
    boot.initrd.supportedFilesystems.iso9660 = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable ISO 9660 inside initrd";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "ISO-related packages to include in initrd";
      };
    };

    # Stage 2 (実行時) 用
    boot.supportedFilesystems.iso9660 = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable ISO 9660 on the system";
      };

      packages = lib.mkOption {
        type = with lib.types; listOf package;
        default = [];
        description = "ISO-related packages to include on the system";
      };
    };
  };

  config = lib.mkMerge [
    # Stage 2
    (lib.mkIf config.boot.supportedFilesystems.iso9660.enable {
      boot.kernelModules = ["isofs"];
    })

    # Stage 1 (initrd)
    (lib.mkIf config.boot.initrd.supportedFilesystems.iso9660.enable {
      # ※ カーネルモジュール名は "iso9660" ではなく "isofs"
      boot.initrd.availableKernelModules = ["isofs"];
    })
  ];
}
