{
  lib,
  config,
  ...
}: let
  inherit (lib) mkOption types;

  dirOpts = types.submodule {
    options = {
      path = mkOption {
        type = types.str;
        description = "Absolute path of the directory to create";
      };
      mode = mkOption {
        type = types.str;
        default = "0755";
        description = "Permissions (octal string, e.g. '0755')";
      };
      user = mkOption {
        type = types.str;
        default = "root";
        description = "Owner username";
      };
      group = mkOption {
        type = types.str;
        default = "root";
        description = "Owner group name";
      };
    };
  };

  fileOpts = types.submodule {
    options = {
      path = mkOption {
        type = types.str;
        description = "Absolute path of the file to create and persist";
      };
      mode = mkOption {
        type = types.str;
        default = "0644";
        description = "Permissions (octal string, e.g. '0644')";
      };
      user = mkOption {
        type = types.str;
        default = "root";
        description = "Owner username";
      };
      group = mkOption {
        type = types.str;
        default = "root";
        description = "Owner group name";
      };
    };
  };
in {
  options = {
    system.stateDirectories = mkOption {
      type = types.listOf dirOpts;
      default = [];
      description = "Directories created and permissioned by neet-activate on boot and switch";
    };

    system.stateFiles = mkOption {
      type = types.listOf fileOpts;
      default = [];
      description = "Files created and permissioned by neet-activate on boot and switch";
    };
  };

  config = {
    # FHS 基本骨格ディレクトリ
    system.stateDirectories = [
      {
        path = "/mnt";
        mode = "0755";
      }
      {
        path = "/media";
        mode = "0755";
      }
      {
        path = "/opt";
        mode = "0755";
      }
      {
        path = "/srv";
        mode = "0755";
      }
      {
        path = "/root";
        mode = "0700";
      }
      {
        path = "/tmp";
        mode = "1777";
      }
      {
        path = "/var/log";
        mode = "0755";
      }
      {
        path = "/var/lib";
        mode = "0755";
      }
      {
        path = "/var/db";
        mode = "0755";
      }
      {
        path = "/var/empty";
        mode = "0755";
      }
      {
        path = "/run/lock";
        mode = "1777";
      }
      {
        path = "/run/sessiond";
        mode = "0755";
      }
      {
        path = "/etc/neet-os";
        mode = "0755";
      }
    ];

    # neet-activate 用のメタデータ出力
    environment.etc."state-directories.json".text =
      builtins.toJSON config.system.stateDirectories;

    environment.etc."state-files.json".text =
      builtins.toJSON config.system.stateFiles;
  };
}
