{
  config,
  lib,
  ...
}: let
  cfg = config.neet.security.privileges;
in {
  imports = [
    ./sudo-rs.nix
    ./doas.nix
  ];

  options.neet.security.privileges = {
    backend = lib.mkOption {
      type = lib.types.enum ["sudo-rs" "doas"];
      default = "sudo-rs";
      description = "特権昇格に使用するバックエンドの実装";
    };

    wheelNeedsPassword = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "wheel グループにパスワードを要求するか";
    };

    command = lib.mkOption {
      type = lib.types.str;
      description = "他のモジュールが使用すべき特権ラッパーへの絶対パス";
    };

    rules = lib.mkOption {
      type = with lib.types;
        listOf (submodule {
          options = {
            users = lib.mkOption {
              type = listOf (either str int);
              default = [];
              description = "ルールを適用するユーザー名または UID の一覧";
            };
            groups = lib.mkOption {
              type = listOf (either str int);
              default = [];
              description = "ルールを適用するグループ名または GID の一覧";
            };
            command = lib.mkOption {
              type = str;
              default = "ALL";
              description = "実行を許可するコマンドの絶対パス（または \"ALL\"）";
            };
            args = lib.mkOption {
              type = str;
              default = "";
              description = "コマンドに許可する引数指定（空文字の場合は制限なし／バックエンドの仕様に従う）";
            };
            runAs = lib.mkOption {
              type = str;
              default = "ALL";
              description = "実行先ユーザー（または \"ALL\"）";
            };
            requirePassword = lib.mkOption {
              type = bool;
              default = true;
              description = "実行時にパスワード認証を要求するかどうか";
            };
          };
        });
      default = [];
      description = "システム全体で共有される特権昇格ルール";
    };
  };

  config = {
    # 選択されたバックエンドの PAM サービスを有効化するだけ（内容は pam.nix のデフォルトが使われる）
    neet.security.pam.services.${
      if cfg.backend == "sudo-rs"
      then "sudo"
      else "doas"
    } = {};
  };
}
