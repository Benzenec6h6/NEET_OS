{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.neet.users;

  # 初期 /etc/shadow の行生成
  # initialHashedPassword があればそれを使い、なければ "!" (ロック)
  mkShadowLine = name: u: let
    passHash =
      if u.initialHashedPassword != null
      then u.initialHashedPassword
      else "!";
  in "${name}:${passHash}:19700:0:99999:7:::";

  # シークレットからハッシュを注入する必要があるユーザー一覧
  usersWithSecret = filterAttrs (_: u: u.hashedPasswordSecret != null) cfg;

  # コマンドのピン留め (セキュリティ担保と PATH 非依存化)
  core = pkgs.coreutils;
  sed = "${pkgs.gnused}/bin/sed";

  # s6-rc で実行する注入スクリプト
  applyScript = concatStringsSep "\n" (
    mapAttrsToList (name: u: ''
      _secret_file="/run/secrets/by-name/${u.hashedPasswordSecret}"
      if [ -s "$_secret_file" ]; then
        # cat を絶対パス化
        _hash=$(${core}/bin/cat "$_secret_file")
        # sed を絶対パス化 (区切り文字は | )
        ${sed} -i "s|^${name}:[^:]*:|${name}:''${_hash}:|" /etc/shadow
      else
        echo "shadow: [warning] Secret for user ${name} not found at $_secret_file"
      fi
    '')
    usersWithSecret
  );
in {
  config = {
    environment.systemPackages = [pkgs.shadow];
    neet.gids.shadow = lib.mkDefault 15;

    assertions =
      mapAttrsToList (name: u: {
        assertion = config.neet.secrets ? ${u.hashedPasswordSecret};
        message = "neet.users.${name}.hashedPasswordSecret ‘${u.hashedPasswordSecret}’ has no corresponding neet.secrets definition.";
      })
      usersWithSecret;

    # 1. ベースとなる /etc/shadow の生成
    environment.etc."shadow" = {
      text = concatStringsSep "\n" (mapAttrsToList mkShadowLine cfg) + "\n";
      mode = "0600";
    };

    # 2. シークレットを使うユーザーが存在する場合のみ、s6-rc ワンショットサービスを定義
    system.s6-rc.services = {
      # 対象者がいる時だけこの属性が有効化される
      apply-shadow-secrets = mkIf (usersWithSecret != {}) {
        type = "oneshot";
        format = "sh";
        autoStart = true;
        dependencies = ["secrets"];

        up = ''
          if [ -L /etc/shadow ]; then
            _store_target=$(${core}/bin/readlink -f /etc/shadow)
            ${core}/bin/cp "$_store_target" /etc/shadow.tmp
            ${core}/bin/chmod 0600 /etc/shadow.tmp
            ${core}/bin/mv -f /etc/shadow.tmp /etc/shadow
          fi

          ${applyScript}
        '';

        down = "";
      };

      # 認証の準備完了を表すバンドル
      user-accounts = {
        type = "bundle";
        contents = optional (usersWithSecret != {}) "apply-shadow-secrets";
      };
    };
  };
}
