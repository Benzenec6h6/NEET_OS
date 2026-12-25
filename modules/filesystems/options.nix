{lib, ...}: let
  mountOpts = {name, ...}: {
    options = {
      mountPoint = lib.mkOption {
        type = lib.types.str;
        default = name;
        description = "Mount point path (defaults to the attribute name if omitted).";
      };
      device = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Device path, UUID/LABEL specifier, or pseudo-filesystem name to mount.";
      };
      fsType = lib.mkOption {
        type = lib.types.str;
        default = "auto";
        description = "Filesystem type (e.g., ext4, btrfs, vfat). Defaults to auto if omitted.";
      };
      options = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["defaults"];
        description = "List of mount options passed to mount.";
      };
      neededForBoot = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "If true, this mount is performed in Stage 1 (initrd) and treated as alreadyMounted in Stage 2.";
      };
      resetOnBoot = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "If true, reset/roll back Btrfs subvolumes (etc.) immediately before mounting.";
      };
      keepOldRoots = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 3;
        description = "Number of previous generations to retain when resetOnBoot = true.";
      };
      dump = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = "fstab dump field (backup flag). Usually 0.";
      };
      pass = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = "fstab pass field (fsck order). Usually 0.";
      };
      initrdOnly = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "If true, this mount is a staging mount used only inside the initrd. Mounted at an absolute path instead of under the root, and omitted from the Stage 2 plan/fstab (requires neededForBoot = true).";
      };
      requires = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "Mount point(s) in boot.fileSystems that must be mounted first (for ordering staging mounts).";
      };
      isFile = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "If true, treat the mount target as a single file, creating its parent directories and an empty target file beforehand (for bind mounts).";
      };
    };
  };
in {
  options.boot = {
    # ユーザーが実際に触るのはここだけ
    fileSystems = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule mountOpts);
      default = {};
      description = "Filesystem definitions on physical disks.";
    };
    # OS側が内部的に必要とする固定の仮想マウント（proc, sysなど）。ユーザーは通常触らない。
    virtualFileSystems = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule mountOpts);
      default = {};
      description = "Virtual filesystems mounted persistently in Stage 2.";
    };
  };
}
