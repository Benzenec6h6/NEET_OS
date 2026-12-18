{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.boot.loader.efistub;
  espSync = config.system.build.espSync;
  efistubSync = config.system.build.efistubSync;

  sbFlags =
    lib.optionalString config.boot.secureBoot.enable
    "--key '${toString config.boot.secureBoot.keyPath}' --cert '${toString config.boot.secureBoot.certPath}'";

  limitFlags =
    lib.optionalString (config.boot.loader.generationLimit != null)
    "--max-generations ${toString config.boot.loader.generationLimit}";

  tpmFlags =
    lib.optionalString config.boot.secureBoot.enable
    "--tpm-key '${toString config.boot.secureBoot.tpmPolicyKeyPath}' --tpm-pub '${toString config.boot.secureBoot.tpmPolicyPubPath}'";

  installBootloader = pkgs.writeShellScript "install-efistub" ''
    set -euo pipefail

    export PATH="${lib.makeBinPath [
      pkgs.efibootmgr
      pkgs.coreutils
      pkgs.util-linux
      pkgs.sbsigntool
      pkgs.systemd
    ]}:$PATH"

    echo "==> [install-efistub] 1/2: Synchronizing payloads to ESP..."
    ${espSync}/bin/esp-sync ${sbFlags} ${tpmFlags} ${limitFlags} "$BOOT_DIR"

    echo "==> [install-efistub] 2/2: Synchronizing UEFI NVRAM entries..."
    exec ${efistubSync}/bin/efistub-sync \
      ${limitFlags} "${cfg.bootDir}" "${cfg.efiDisk}" "${toString cfg.efiPartition}"
  '';
in {
  options.boot.loader.efistub = {
    enable = lib.mkEnableOption "EFISTUB direct bootloader for NEET OS";

    bootDir = lib.mkOption {
      type = lib.types.str;
      default = "/boot";
      description = "ESP のマウント先";
    };

    efiDisk = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "ESP が存在するディスクデバイス名 (空の場合は自動検出)";
    };

    efiPartition = lib.mkOption {
      type = lib.types.int;
      default = 1;
      description = "ESP のパーティション番号 (efiDisk を手動指定した場合のみ使用)";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.efibootmgr
      espSync
      efistubSync
      (pkgs.writeScriptBin "install-bootloader" ''
        #!${pkgs.execline}/bin/execlineb -P
        ${installBootloader}
      '')
    ];

    system.build.installBootLoader = installBootloader;
  };
}
