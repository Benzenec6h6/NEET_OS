{
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkOption types;

  subvolumeOpts = {
    options = {
      mountPoint = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Mount point. If null, the subvolume is created without being mounted.";
      };
      options = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["compress=zstd" "noatime"];
        description = "Mount options (subvol= is added automatically).";
      };
      neededForBoot = mkOption {
        type = types.nullOr types.bool;
        default = null;
        description = "Auto-detected if null (/, /nix, /nix/store, /usr, persistPath when impermanence is enabled, and subvolumes with resetOnBoot = true).";
      };
      resetOnBoot = mkOption {
        type = types.bool;
        default = false;
        description = "Move the old subvolume into old_roots/ and recreate it on boot (handled by neet-mount).";
      };
      keepOldRoots = mkOption {
        type = types.ints.unsigned;
        default = 3;
        description = "Number of old generations to keep when resetOnBoot is enabled.";
      };
    };
  };

  contentOpts = {
    options = {
      type = mkOption {
        type = types.enum ["vfat" "ext4" "btrfs" "swap" "luks"];
        description = "Filesystem or container type.";
      };
      label = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Filesystem label. Defaults to the partition name if null.";
      };
      uuid = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "UUID passed to mkfs / luksFormat.";
      };
      mountPoint = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Mount point (must be null for btrfs subvolumes or LUKS).";
      };
      options = mkOption {
        type = types.listOf types.str;
        default = ["defaults"];
        description = "Mount options.";
      };
      neededForBoot = mkOption {
        type = types.nullOr types.bool;
        default = null;
        description = "Explicitly specify whether this mount is needed for boot.";
      };
      extraMkfsArgs = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Additional arguments passed to mkfs.";
      };
      subvolumes = mkOption {
        type = types.attrsOf (types.submodule subvolumeOpts);
        default = {};
        description = "Btrfs subvolumes.";
      };

      # LUKS-specific options
      luksName = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Device-mapper name (/dev/mapper/<name>). Defaults to 'crypt_<partition.name>' if null.";
      };
      keySecret = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Name of the neet.secrets entry used for TPM unlocking in Stage 1 (e.g., 'luks-root-key').";
      };
      content = mkOption {
        type = types.nullOr (types.submodule contentOpts);
        default = null;
        visible = "shallow";
        description = "Content inside the LUKS container (e.g., btrfs, ext4). Same type as the parent content (recursion omitted from docs).";
      };
      extraLuksArgs = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Additional arguments passed to cryptsetup luksFormat.";
      };
    };
  };

  partitionOpts = {
    options = {
      name = mkOption {
        type = types.str;
        description = "GPT partition name (must be unique within the disk).";
      };
      size = mkOption {
        type = types.str;
        default = "100%";
        example = "512M";
        description = "Partition size with K/M/G/T suffix, or 100% (remaining space; only allowed on the last partition).";
      };
      typeCode = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "sgdisk type code. Auto-selected from content if null (vfat=ef00, swap=8200, others=8300).";
      };
      guid = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Partition GUID (PARTUUID). Deterministically generated from <disk>/<partition> if null.";
      };
      content = mkOption {
        type = types.nullOr (types.submodule contentOpts);
        default = null;
        description = "Partition content. Left unformatted if null.";
      };
    };
  };

  diskOpts = {
    options = {
      device = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/dev/disk/by-id/nvme-XXXX";
        description = "Physical device path (/dev/disk/by-* only). If null, used for image generation only, or passed via --device on bare metal.";
      };
      partitions = mkOption {
        type = types.listOf (types.submodule partitionOpts);
        default = [];
        description = "List of partitions in GPT order.";
      };
    };
  };
in {
  options.disks = {
    devices = mkOption {
      type = types.attrsOf (types.submodule diskOpts);
      default = {};
      description = "Declarative disk layout. disk-plan.json and boot.fileSystems (via mkDefault) are derived from this.";
    };
    deviceReference = mkOption {
      type = types.enum ["partuuid" "uuid"];
      default = "partuuid";
      description = ''
        Identifier used for boot.fileSystems.*.device.
        Both options require /dev/disk/by-* symlinks to be created in the initrd (see mdevd-disk.sh).
      '';
    };
    package = mkOption {
      type = types.package;
      default = (pkgs.callPackage ../../pkgs/inieet {}).neetDisk;
      description = "Package containing the neet-disk binary (build artifact from pkgs/inieet).";
    };
  };
}
