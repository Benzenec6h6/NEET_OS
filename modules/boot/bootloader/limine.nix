{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.boot.loader.limine;
  espSync = config.system.build.espSync;
  limineInstall = config.system.build.limineInstall;
  liminePkg = cfg.package;

  sbFlags =
    lib.optionalString config.boot.secureBoot.enable
    "--key '${toString config.boot.secureBoot.keyPath}' --cert '${toString config.boot.secureBoot.certPath}'";

  limitFlags =
    lib.optionalString (config.boot.loader.generationLimit != null)
    "--max-generations ${toString config.boot.loader.generationLimit}";

  tpmFlags =
    lib.optionalString config.boot.secureBoot.enable
    "--tpm-key '${toString config.boot.secureBoot.tpmPolicyKeyPath}' --tpm-pub '${toString config.boot.secureBoot.tpmPolicyPubPath}'";

  installBootloader = pkgs.writeShellScript "install-limine" ''
    set -euo pipefail

    export PATH="${pkgs.systemd}/lib/systemd:${lib.makeBinPath [
      liminePkg
      pkgs.efibootmgr
      pkgs.coreutils
      pkgs.util-linux
      pkgs.sbsigntool
    ]}:$PATH"

    BOOT_DIR="${cfg.bootDir}"
    LIMINE_PKG="${liminePkg}"

    echo "==> [install-limine] 1/2: Synchronizing payloads to ESP..."
    ${espSync}/bin/esp-sync ${sbFlags} ${tpmFlags} ${limitFlags} "$BOOT_DIR"

    echo "==> [install-limine] 2/2: Updating Limine binaries, config and NVRAM..."
    exec ${limineInstall}/bin/limine-install \
      --timeout "${toString cfg.timeout}" \
      ${limitFlags} \
      ${sbFlags} "$BOOT_DIR" "$LIMINE_PKG"
  '';
in {
  options = {
    boot.loader.limine = {
      enable = lib.mkEnableOption "Limine bootloader for NEET OS";

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.limine;
        description = "Limine package containing UEFI binaries.";
      };

      bootDir = lib.mkOption {
        type = lib.types.str;
        default = "/boot";
        description = "Mount point of the EFI System Partition (ESP).";
      };

      timeout = lib.mkOption {
        type = lib.types.int;
        default = 5;
        description = "Timeout in seconds before booting the default entry.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    system.build.installBootLoader = installBootloader;

    environment.systemPackages = [
      espSync
      limineInstall
      (pkgs.writeScriptBin "install-bootloader" ''
        #!${pkgs.execline}/bin/execlineb -P
        ${installBootloader}
      '')
    ];
  };
}
