{
  config,
  lib,
  ...
}: let
  cgroupOpts = {...}: {
    options = {
      path = lib.mkOption {
        type = lib.types.str;
        example = "/sys/fs/cgroup/system/nix-daemon";
        description = "作成する cgroup v2 ディレクトリの絶対パス";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "root";
        description = "cgroup ディレクトリの所有者ユーザー（権限委譲先）";
      };
      group = lib.mkOption {
        type = lib.types.str;
        default = "root";
        description = "cgroup ディレクトリの所有者グループ（権限委譲先）";
      };
      subtree_control = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "cgroup.subtree_control に書き込む値（例: \"+cpu +memory +pids\"）。null の場合は変更しない";
      };
      settings = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = "cgroup 内の制御ファイル名と書き込む値の属性セット（例: { \"memory.max\" = \"2G\"; }）";
      };
    };
  };
in {
  options.system.cgroups = lib.mkOption {
    type = lib.types.listOf (lib.types.submodule cgroupOpts);
    default = [];
    description = "cgroup v2 nodes to be pre-created by neet-activate";
  };

  config = {
    # /etc/cgroup-plan.json として出力する
    environment.etc."cgroup-plan.json".text = builtins.toJSON config.system.cgroups;

    # OSの基本骨格として最初から作っておくグループ
    system.cgroups = [
      {
        path = "/sys/fs/cgroup/system";
        subtree_control = "+cpu +memory +pids";
      }
      {
        path = "/sys/fs/cgroup/user";
        subtree_control = "+cpu +memory +pids";
      }
      {
        path = "/sys/fs/cgroup/init";
        subtree_control = "+cpu +memory +pids";
      }
    ];
  };
}
