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
        description = "作成するディレクトリの絶対パス";
      };
      mode = mkOption {
        type = types.str;
        default = "0755";
        description = "パーミッション（8進数文字列 例: '0755'）";
      };
      user = mkOption {
        type = types.str;
        default = "root";
        description = "所有ユーザー名";
      };
      group = mkOption {
        type = types.str;
        default = "root";
        description = "所有グループ名";
      };
    };
  };

  fileOpts = types.submodule {
    options = {
      path = mkOption {
        type = types.str;
        description = "作成・永続化するファイルの絶対パス";
      };
      mode = mkOption {
        type = types.str;
        default = "0644";
        description = "パーミッション（8進数文字列 例: '0644'）";
      };
      user = mkOption {
        type = types.str;
        default = "root";
        description = "所有ユーザー名";
      };
      group = mkOption {
        type = types.str;
        default = "root";
        description = "所有グループ名";
      };
    };
  };
in {
  options = {
    system.stateDirectories = mkOption {
      type = types.listOf dirOpts;
      default = [];
      description = "neet-activate によって起動時/切り替え時に作成・権限設定されるディレクトリ群";
    };

    system.stateFiles = mkOption {
      type = types.listOf fileOpts;
      default = [];
      description = "neet-activate によって起動時/切り替え時に作成・権限設定されるファイル群";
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
