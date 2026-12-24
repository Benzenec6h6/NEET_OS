{lib, ...}: {
  isUser ? false,
  username ? null,
  home ? (
    if username != null
    then "/home/${username}"
    else null
  ),
}:
with lib;
  {
    name,
    config,
    ...
  }: let
    # 確実に文字列としてホームディレクトリを解決
    resolvedHome =
      if home != null
      then home
      else if username != null
      then "/home/${username}"
      else "/var/empty";
  in {
    options = {
      type = mkOption {
        type = types.enum ["longrun" "oneshot" "bundle"];
        description = "s6-rc サービスの種別（longrun / oneshot / bundle）";
      };
      run = mkOption {
        type = types.lines;
        default = "";
        description = "type = \"longrun\" のときに実行する起動スクリプト本文";
      };
      up = mkOption {
        type = types.lines;
        default = "";
        description = "type = \"oneshot\" の起動時に実行するスクリプト本文";
      };
      down = mkOption {
        type = types.lines;
        default = "";
        description = "type = \"oneshot\" の停止時に実行するスクリプト本文";
      };
      dependencies = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "このサービスより先に起動しておくべき依存サービス名一覧";
      };
      notification-fd = mkOption {
        type = types.nullOr types.int;
        default = null;
        description = "longrun サービスの readiness notification に使うファイルディスクリプタ番号（null の場合は無効）";
      };
      format = mkOption {
        type = types.enum ["execline" "sh"];
        default = "execline";
        description = "oneshot スクリプトの記述言語 (execline または sh)";
      };
      autoStart = mkOption {
        type = types.bool;
        default = true;
        description = "ブート時/セッション開始時に自動起動する (top bundle に含める) かどうか";
      };
      contents = mkOption {
        type = types.listOf types.str;
        default = [];
        description = ''
          type = "bundle" のときのメンバー(サービス名。ログ付きなら元の名前でよい)。
          バンドル側がメンバーを決める場合に使う。メンバー側から参加させたい場合は partOf を使う。
        '';
      };
      partOf = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "このサービスを所属させるバンドル一覧。メンバーが分散するもの (例: graphical-session) 向け。";
      };

      envdirs = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "起動前に s6-envdir で読み込む環境変数ディレクトリ一覧";
      };

      onSwitch = mkOption {
        type = types.enum ["restart-if-changed" "always" "never"];
        default = "restart-if-changed";
        description = ''
          switch 時の扱い。
          restart-if-changed: 定義が変わったときだけ再起動
          always: 毎回再起動(収束系 oneshot 向け)
          never: 自動では再起動しない。変更は保留され、次の再起動で反映される
        '';
      };

      loadSecrets = mkOption {
        type = types.bool;
        default = false;
        description = "シークレット復号サービスへの依存と読み込みを自動化";
      };

      log = {
        enable = mkOption {
          type = types.bool;
          default = config.type == "longrun";
          defaultText = literalExpression ''config.type == "longrun"'';
          description = "s6-log によるロガーの自動生成";
        };
        user = mkOption {
          type = types.str;
          default =
            if isUser
            then username
            else "s6log";
          description = "s6-log を実行するユーザー";
        };
        dirs = mkOption {
          type = types.listOf types.str;
          default =
            if isUser
            then ["${resolvedHome}/.local/state/log/${name}"]
            else ["/var/log/${name}"];
          description = "事前に作成するログディレクトリ";
        };
        args = mkOption {
          type = types.listOf types.str;
          default = ["n10" "s1000000" "T" (head config.log.dirs)];
          description = "s6-log に渡す引数";
        };
      };

      logRun = mkOption {
        type = types.nullOr types.lines;
        default = null;
        description = "ロガーの run スクリプトを丸ごと上書きする";
      };
    };
  }
