{
  pkgs,
  lib,
  config,
  ...
}: let
  # etc フォルダ内の各ファイルの設定
  etcOpts = {
    name,
    config,
    ...
  }: {
    options = {
      text = lib.mkOption {
        type = lib.types.nullOr lib.types.lines;
        default = null;
        description = "ファイル内容の文字列（指定すると source に自動で設定される）";
      };
      source = lib.mkOption {
        type = lib.types.path;
        description = "配置するソースファイルのパス（text 指定時は自動設定）";
      };
      target = lib.mkOption {
        type = lib.types.str;
        default = name;
        description = "/etc からの相対配置パス（省略時は属性名を使用）";
      };
      mode = lib.mkOption {
        type = lib.types.str;
        default = "symlink";
        description = "配置モード（\"symlink\" でシンボリックリンク、それ以外の権限指定時は実体配置用の .mode / .uid / .gid を生成）";
      };
      uid = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = "mode が \"symlink\" 以外のときの所有者 UID";
      };
      gid = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = "mode が \"symlink\" 以外のときの所有グループ GID";
      };
    };
    config.source = lib.mkIf (config.text != null) (pkgs.writeText "etc-${name}" config.text);
  };

  # ストア内の etc ディレクトリ構造の生成
  etcDirectory = pkgs.runCommand "etc-static-dir" {} ''
    mkdir -p $out
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: value: ''
        mkdir -p "$out/$(dirname "${value.target}")"
        ln -s "${value.source}" "$out/${value.target}"
        ${lib.optionalString (value.mode != "symlink") ''
          echo "${value.mode}" > "$out/${value.target}.mode"
          echo "+${toString value.uid}" > "$out/${value.target}.uid"
          echo "+${toString value.gid}" > "$out/${value.target}.gid"
        ''}
      '')
      config.environment.etc)}
  '';
in {
  options = {
    environment.etc = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule etcOpts);
      default = {};
      description = "/etc 配下に配置する静的ファイル群";
    };

    system.etc.package = lib.mkOption {
      internal = true;
      type = lib.types.path;
    };

    system.etc.bin = lib.mkOption {
      internal = true;
      type = lib.types.package;
    };
  };

  config = {
    system.etc.package = etcDirectory;
    # inieet.nix が定義した neetActivate を参照
    system.etc.bin = config.system.build.neetActivate;
  };
}
