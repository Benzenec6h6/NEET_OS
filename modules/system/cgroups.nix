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
        description = "Absolute path of the cgroup v2 directory to create";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "root";
        description = "Owner user of the cgroup directory (delegation target)";
      };
      group = lib.mkOption {
        type = lib.types.str;
        default = "root";
        description = "Owner group of the cgroup directory (delegation target)";
      };
      subtree_control = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Value written to cgroup.subtree_control (e.g. \"+cpu +memory +pids\"); null leaves it unchanged";
      };
      settings = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = "Attribute set of control filenames and values inside the cgroup (e.g. { \" memory.max \" = \" 2 G \"; })";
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
