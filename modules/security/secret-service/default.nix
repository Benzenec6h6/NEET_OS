{
  config,
  lib,
  ...
}:
with lib; {
  imports = [
    ./oo7.nix
    ./gnome-keyring.nix
  ];

  options.neet.users = mkOption {
    type = types.attrsOf (types.submodule ({
      name,
      config,
      ...
    }: let
      userOo7 = config.security.oo7.enable or false;
      userGk = config.security.gnome-keyring.enable or false;
    in {
      config = {
        # ─── secret-service バンドルの定義 ───
        s6.services.secret-service = {
          type = "bundle";
          # top バンドルに含めてセッション開始時に自動起動
          autoStart = true;
          contents =
            optional userOo7 "oo7"
            ++ optional userGk "gnome-keyring";
        };
      };
    }));
  };

  config = {
    # システム全体で oo7 と gnome-keyring が同時に有効化されていないかチェック
    assertions = [
      {
        assertion = !(config.neet.security.oo7.enable && config.neet.security.gnome-keyring.enable);
        message = "Both 'oo7' and 'gnome-keyring' are enabled as Secret Service providers. Choose only one.";
      }
    ];
  };
}
