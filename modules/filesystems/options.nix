{lib, ...}: let
  mountOpts = {name, ...}: {
    options = {
      mountPoint = lib.mkOption {
        type = lib.types.str;
        default = name;
      };
      device = lib.mkOption {
        type = lib.types.str;
        default = "";
      };
      fsType = lib.mkOption {
        type = lib.types.str;
        default = "auto";
      };
      options = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["defaults"];
      };
      neededForBoot = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "true の場合、このマウントは Stage 1 (initrd) で行われ、Stage 2 では alreadyMounted として扱われる";
      };
      resetOnBoot = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "true の場合、Btrfs サブボリューム等の場合にマウント直前で初期化・ロールバックを行う";
      };
      keepOldRoots = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 3;
      };
      dump = lib.mkOption {
        type = lib.types.int;
        default = 0;
      };
      pass = lib.mkOption {
        type = lib.types.int;
        default = 0;
      };
      initrdOnly = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "true の場合、initrd 内だけで使う足場。root 配下ではなく絶対パスにマウントされ、stage2 の plan / fstab には現れない（neededForBoot = true が必要）";
      };
      requires = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "先にマウントしておくべき boot.fileSystems の mountPoint（足場同士の順序用）";
      };
      isFile = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "true の場合、マウント対象を単一ファイルとして扱い、親ディレクトリの掘り下げと空ファイルの事前作成を行います（bind マウント用）";
      };
    };
  };
in {
  options.boot = {
    # ユーザーが実際に触るのはここだけ
    fileSystems = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule mountOpts);
      default = {};
      description = "実ディスク上のファイルシステム定義";
    };
    # OS側が内部的に必要とする固定の仮想マウント（proc, sysなど）。ユーザーは通常触らない。
    virtualFileSystems = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule mountOpts);
      default = {};
      description = "Stage 2 で常時マウントされる仮想ファイルシステム";
    };
  };
}
