{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.images.raw;
  toplevel = config.system.build.toplevel;
  kernel = config.boot.kernelPackages.kernel;

  closure = pkgs.closureInfo {
    rootPaths = [
      toplevel
      kernel
    ];
  };

  # 同一ディレクトリ内のスクリプトを自然に参照
  rootfs =
    pkgs.runCommand "rootfs-staging" {
      nativeBuildInputs = [pkgs.nix pkgs.bash];
      inherit closure toplevel;
    } ''
      bash ${./populate-rootfs.sh}
    '';

  bootloader =
    if (config.boot.loader.efistub.enable or false)
    then "efistub"
    else if (config.boot.loader.limine.enable or false)
    then "limine"
    else throw "images.raw: Enable either boot.loader.limine or boot.loader.efistub.";

  espMount = lib.findFirst (mp: config.boot.fileSystems.${mp}.fsType == "vfat") "/boot" (
    builtins.attrNames config.boot.fileSystems
  );

  diskImage =
    pkgs.runCommand "neet-os-disk-image" {
      nativeBuildInputs =
        [
          config.disks.package
          pkgs.gptfdisk
          pkgs.dosfstools
          pkgs.mtools
          pkgs.btrfs-progs
          pkgs.e2fsprogs
          pkgs.util-linux
          pkgs.coreutils
        ]
        ++ lib.optional (bootloader == "limine") pkgs.limine;

      inherit toplevel rootfs bootloader espMount;
      diskPlan = config.system.build.diskPlan;
      diskName = lib.optionalString (cfg.disk != null) cfg.disk;
      diskSizeM = toString cfg.diskSize;
      liminePkg = pkgs.limine;
      uefiShellPkg = "${pkgs.edk2-uefi-shell}/shell.efi";

      ukiFile =
        if (config.boot.uki.enable or false)
        then "${config.system.build.uki}"
        else "";
    } ''
      bash ${./build-disk-image.sh}
    '';
in {
  options.images.raw = {
    enable = lib.mkEnableOption "Raw GPT disk image builder";

    disk = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Name of the disks.devices entry to image. Uses the sole disk when null.";
    };

    diskSize = lib.mkOption {
      type = lib.types.int;
      default = 4096;
      description = "Disk image size in MiB";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.disks.devices != {};
        message = "images.raw: Define disks.devices to build a disk image.";
      }
    ];
    system.build.diskImage = diskImage;
  };
}
