{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.neet.programs.screen-lock.hyprlock;
  sysConfig = config;

  anyUserEnabled = any (u: u.programs.screen-lock.hyprlock.enable) (attrValues config.neet.users);
  isEnabled = cfg.enable || anyUserEnabled;
in {
  options = {
    # ─── システム全体の設定（PAM・パッケージ・システム共通フォールバック） ───
    neet.programs.screen-lock.hyprlock = {
      enable = mkEnableOption "hyprlock (Wayland screen locker)";

      package = mkOption {
        type = types.package;
        default = pkgs.hyprlock;
        description = "hyprlock package to use";
      };

      defaultConfig = mkOption {
        type = types.lines;
        default = ''
          background {
              monitor =
              color = rgba(25, 20, 20, 1.0)
          }
          input-field {
              monitor =
              size = 200, 50
              outline_thickness = 3
              dots_size = 0.33
              dots_spacing = 0.15
              fade_on_empty = false
          }
        '';
        description = "Default configuration used as /etc/hypr/hyprlock.conf when no user config is set";
      };
    };

    # ─── ユーザーごとの設定 ───
    neet.users = mkOption {
      type = types.attrsOf (types.submodule ({
        name,
        config,
        ...
      }: let
        userCfg = config.programs.screen-lock.hyprlock;
        hasConfigFile = userCfg.configFile != null;
        hasExtraConfig = userCfg.extraConfig != "";
        hasConfig = hasConfigFile || hasExtraConfig;

        targetConfig =
          if hasConfigFile
          then userCfg.configFile
          else pkgs.writeText "hyprlock-${name}.conf" userCfg.extraConfig;
      in {
        options.programs.screen-lock.hyprlock = {
          enable = mkOption {
            type = types.bool;
            # システムで有効、かつ sessionUsers ならデフォルトで利用可能
            default = cfg.enable && (hasAttr name sysConfig.neet.sessionUsers);
            description = "Whether to enable hyprlock for user '${name}'";
          };

          configFile = mkOption {
            type = types.nullOr types.path;
            default = null;
            description = "External hyprlock.conf file path";
          };

          extraConfig = mkOption {
            type = types.lines;
            default = "";
            description = "Inline user-specific hyprlock configuration";
          };
        };

        config = mkIf (userCfg.enable && hasConfig) {
          assertions = [
            {
              assertion = !(hasConfigFile && hasExtraConfig);
              message = "neet.users.${name}.programs.screen-lock.hyprlock: cannot set both `configFile` and `extraConfig`.";
            }
          ];

          # ★ ユーザーの ~/.config/hypr/hyprlock.conf に配置
          xdg.configFile."hypr/hyprlock.conf".source = targetConfig;
        };
      }));
    };
  };

  config = mkIf isEnabled {
    environment.systemPackages = [cfg.package];

    # PAM 認証の登録 (これがないとロック解除不可)
    neet.security.pam.services.hyprlock = {};

    # ユーザー設定がない場合のフォールバック用
    environment.etc."hypr/hyprlock.conf" = mkIf (cfg.defaultConfig != "") {
      text = cfg.defaultConfig;
    };
  };
}
