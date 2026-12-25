{
  config,
  pkgs,
  lib,
  ...
}:
with lib; let
  cfg = config.programs.jujutsu;
  tomlFormat = pkgs.formats.toml {};

  # システム共通設定の構築
  systemUserConfig = filterAttrs (_: v: v != null) {
    name = cfg.userName;
    email = cfg.userEmail;
  };

  systemFinalConfig =
    recursiveUpdate
    (optionalAttrs (systemUserConfig != {}) {user = systemUserConfig;})
    cfg.settings;

  anyUserEnabled = cfg.enable || any (u: u.programs.jujutsu.enable) (attrValues config.neet.users);
in {
  options = {
    # ─── システム共通設定 ───
    programs.jujutsu = {
      enable = mkEnableOption "Jujutsu (jj) version control system";

      package = mkPackageOption pkgs "jujutsu" {};

      userName = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "System-wide default commit username";
      };

      userEmail = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "System-wide default commit email address";
      };

      enableDynamicCompletion = mkOption {
        type = types.bool;
        default = false;
        description = "Whether to enable dynamic jujutsu completions (branches and revisions) in interactive shells";
      };

      settings = mkOption {
        type = tomlFormat.type;
        default = {};
        description = "System-wide jj configuration (/etc/jj/config.toml)";
      };
    };

    # ─── ユーザーごとの設定 ───
    neet.users = mkOption {
      type = types.attrsOf (types.submodule ({
        name,
        config,
        ...
      }: let
        userCfg = config.programs.jujutsu;

        userIdentConfig = filterAttrs (_: v: v != null) {
          name = userCfg.userName;
          email = userCfg.userEmail;
        };

        userFinalConfig =
          recursiveUpdate
          (optionalAttrs (userIdentConfig != {}) {user = userIdentConfig;})
          userCfg.settings;
      in {
        options.programs.jujutsu = {
          enable = mkOption {
            type = types.bool;
            default = cfg.enable && config.isSessionUser;
            description = "Whether to enable jujutsu configuration for user '${name}'";
          };

          userName = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "Commit author name for user '${name}'";
          };

          userEmail = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "Commit author email for user '${name}'";
          };

          settings = mkOption {
            type = tomlFormat.type;
            default = {};
            description = "User-specific jj configuration (~/.config/jj/config.toml)";
          };
        };

        config = mkIf userCfg.enable {
          xdg.configFile."jj/config.toml" = mkIf (userFinalConfig != {}) {
            source = tomlFormat.generate "jj-user-config.toml" userFinalConfig;
          };
        };
      }));
    };
  };

  config = mkIf anyUserEnabled {
    environment.systemPackages = [cfg.package];

    # システム共通設定 (/etc/jj/config.toml)
    environment.etc."jj/config.toml" = mkIf (systemFinalConfig != {}) {
      source = tomlFormat.generate "jj-config.toml" systemFinalConfig;
    };

    # シェル補完設定
    programs.bash.interactiveShellInit = mkIf (config.programs.bash.enable && cfg.enableDynamicCompletion) ''
      # jujutsu dynamic completion
      source <(COMPLETE=bash ${getExe cfg.package})
    '';

    programs.zsh.interactiveShellInit = mkIf (config.programs.zsh.enable && cfg.enableDynamicCompletion) ''
      # jujutsu dynamic completion
      source <(COMPLETE=zsh ${getExe cfg.package})
    '';
  };
}
