{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.neet.users;

  # etc.nix と同様の汎用ファイル配置オプション
  fileOpts = {
    name,
    config,
    ...
  }: {
    options = {
      text = mkOption {
        type = types.nullOr types.lines;
        default = null;
        description = "ファイル内容の文字列（指定すると source に自動で設定される）";
      };
      source = mkOption {
        type = types.path;
        description = "配置するソースファイルのパス（text 指定時は自動設定）";
      };
      target = mkOption {
        type = types.str;
        default = name;
        description = "ユーザーホーム ($HOME) からの相対パス";
      };
    };
    config.source = mkIf (config.text != null) (pkgs.writeText "user-file-${name}" config.text);
  };

  # ユーザーの基底オプション
  userOpts = {
    name,
    config,
    options,
    ...
  }: {
    options = {
      assertions = mkOption {
        type = types.listOf types.unspecified;
        default = [];
        internal = true;
        description = "ユーザー '${name}' 設定のアサーション一覧";
      };
      warnings = mkOption {
        type = types.listOf types.str;
        default = [];
        internal = true;
        description = "ユーザー '${name}' 設定の警告一覧";
      };
      uid = mkOption {
        type = types.int;
        description = "User ID";
      };
      gid = mkOption {
        type = types.int;
        description = "Group ID";
      };
      shell = mkOption {
        type = types.str;
        default = "/bin/sh";
        description = "ユーザーのログインシェルパス";
      };
      home = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "ホームディレクトリの絶対パス（null の場合は /home/<name>）";
      };
      createHome = mkOption {
        type = types.bool;
        default = true;
        description = "ホームディレクトリを自動作成するかどうか";
      };
      createRuntimeDir = mkOption {
        type = types.bool;
        default = true;
        description = "/run/user/<uid> を作成するかどうかのフラグ（isSessionUser の既定判定に使用）";
      };

      # このユーザーがログインセッション・ランタイムサービスを持つか
      isSessionUser = mkOption {
        type = types.bool;
        default = config.createRuntimeDir && (options.uid.isDefined && config.uid >= 1000);
        defaultText = literalExpression "config.createRuntimeDir && config.uid >= 1000";
        description = "ログインしてユーザーセッション・s6サービスを実行する人間ユーザーかどうか";
      };

      description = mkOption {
        type = types.str;
        default = "";
        description = "/etc/passwd の GECOS（ユーザー説明）フィールド";
      };
      extraGroups = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "プライマリグループ以外に追加で所属させるグループ名一覧";
      };
      initialHashedPassword = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "初期パスワードのハッシュ文字列（null の場合は未指定）";
      };
      hashedPasswordSecret = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "ハッシュ済みパスワードを格納したシークレット名（null の場合は未使用）";
      };

      # ★ 汎用: ユーザー固有 s6-rc サービス定義 (s6.services に配置)
      s6.services = mkOption {
        type = types.attrsOf types.attrs;
        default = {};
        description = "ユーザー '${name}' の s6-rc サービス定義";
      };

      # 汎用: ホームディレクトリ直下のファイル配置
      files = mkOption {
        type = types.attrsOf (types.submodule fileOpts);
        default = {};
        description = "ユーザーホーム直下に配置するファイル群";
      };

      # 汎用: ~/.config 配下のファイル配置ショートカット
      xdg.configFile = mkOption {
        type = types.attrsOf (types.submodule fileOpts);
        default = {};
        description = "~/.config 配下に配置するファイル群";
      };
    };

    config = {
      files =
        mapAttrs' (
          k: v:
            nameValuePair ".config/${k}" {
              source = v.source;
              target = ".config/${v.target}";
            }
        )
        config.xdg.configFile;
    };
  };

  # ストア上に各ユーザーの配置ファイルツリーを構築
  mkUserStaticFiles = name: u:
    pkgs.runCommand "user-${name}-static-files" {} ''
      mkdir -p $out
      ${concatStringsSep "\n" (mapAttrsToList (_: f: ''
          mkdir -p "$out/$(dirname "${f.target}")"
          ln -s "${f.source}" "$out/${f.target}"
        '')
        u.files)}
    '';

  # /etc/passwd, /etc/group 生成
  mkPasswdLine = name: u: let
    homeDir =
      if u.home != null
      then u.home
      else "/home/${name}";
  in "${name}:x:${toString u.uid}:${toString u.gid}:${u.description}:${homeDir}:${u.shell}";

  sharedGids = attrValues config.neet.gids;
  userGroups = filterAttrs (_name: gid: !elem gid sharedGids) (mapAttrs (_name: u: u.gid) cfg);
  allGroups = config.neet.gids // userGroups;

  getUsersInGroup = groupName: gid:
    attrNames (filterAttrs (
        username: userCfg:
          elem groupName userCfg.extraGroups || (hasAttr groupName config.neet.gids && userCfg.gid == gid)
      )
      cfg);

  mkGroupLine = groupName: gid: let
    members = getUsersInGroup groupName gid;
  in "${groupName}:x:${toString gid}:${concatStringsSep "," members}";

  userDirectories = concatLists (mapAttrsToList (
      name: u: let
        homePath =
          if u.home != null
          then u.home
          else "/home/${name}";
        owner = {
          user = name;
          group = toString u.gid;
        };
      in
        optional u.createHome ({
            path = homePath;
            mode = "0755";
          }
          // owner)
        ++ optionals (u.createHome && u.isSessionUser) [
          ({
              path = "${homePath}/.local/state/log";
              mode = "0700";
            }
            // owner)
        ]
        ++ optional u.isSessionUser ({
            path = "/run/user/${toString u.uid}";
            mode = "0700";
          }
          // owner)
    )
    cfg);
in {
  options.neet = {
    users = mkOption {
      type = types.attrsOf (types.submodule userOpts);
      default = {};
      description = "User definitions for NEET_OS";
    };

    gids = mkOption {
      type = types.attrsOf types.int;
      default = {};
      description = "システム全体で共有するグループ名と GID の対応表（/etc/group 生成に使用）";
    };

    sessionUsers = mkOption {
      type = types.attrsOf types.attrs;
      internal = true;
      readOnly = true;
      default = filterAttrs (_name: u: u.isSessionUser) cfg;
    };
  };

  config = {
    assertions = concatMap (u: u.assertions) (attrValues cfg);
    warnings = concatMap (u: u.warnings) (attrValues cfg);

    neet.gids = {
      root = lib.mkDefault 0;
      tty = lib.mkDefault 5;
      wheel = lib.mkDefault 10;
      video = lib.mkDefault 44;
      input = lib.mkDefault 104;
      audio = lib.mkDefault 29;
    };

    environment.etc =
      {
        "passwd".text = concatStringsSep "\n" (mapAttrsToList mkPasswdLine cfg) + "\n";
        "group".text = concatStringsSep "\n" (mapAttrsToList mkGroupLine allGroups) + "\n";
      }
      // mapAttrs' (
        name: u:
          nameValuePair "users/${name}/files" {
            source = mkUserStaticFiles name u;
          }
      ) (filterAttrs (_: u: u.files != {}) cfg);
    system.stateDirectories = userDirectories;

    # ★ 各ユーザーの s6.services を s6-rc に接続
    system.s6-rc.users =
      mapAttrs (_: u: {
        services = u.s6.services;
      })
      config.neet.sessionUsers;
  };
}
