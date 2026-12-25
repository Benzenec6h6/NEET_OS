{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  sysCfg = config.neet.programs.idle.hypridle;

  # いずれかのユーザーで hypridle が選択されているか
  anyUserEnabled = any (u: u.programs.idle.backend == "hypridle") (attrValues config.neet.users);
in {
  options = {
    neet.programs.idle.hypridle = {
      package = mkOption {
        type = types.package;
        default = pkgs.hypridle;
        description = "hypridle package to use";
      };
    };

    neet.users = mkOption {
      type = types.attrsOf (types.submodule ({
        name,
        config,
        ...
      }: let
        userIdleCfg = config.programs.idle;
        userCfg = config.programs.idle.hypridle;
        isEnabled = userIdleCfg.backend == "hypridle";

        hasConfigFile = userCfg.configFile != null;
        hasExtraConfig = userCfg.extraConfig != "";
        hasConfig = hasConfigFile || hasExtraConfig;

        targetConfig =
          if hasConfigFile
          then userCfg.configFile
          else pkgs.writeText "hypridle-${name}.conf" userCfg.extraConfig;
      in {
        options.programs.idle.hypridle = {
          configFile = mkOption {
            type = types.nullOr types.path;
            default = null;
            example = literalExpression "./hypridle.conf";
            description = "External hypridle.conf file path (mutually exclusive with extraConfig)";
          };

          extraConfig = mkOption {
            type = types.lines;
            default = "";
            description = "Inline configuration contents (mutually exclusive with configFile)";
          };
        };

        config = mkIf isEnabled {
          assertions = [
            {
              assertion = !(hasConfigFile && hasExtraConfig);
              message = "neet.users.${name}.programs.idle.hypridle: cannot set both `configFile` and `extraConfig`.";
            }
          ];

          xdg.configFile."hypr/hypridle.conf" = mkIf hasConfig {
            source = targetConfig;
          };

          # ★ partOf は指定せず、純粋なサービスとして定義
          s6.services.hypridle = {
            type = "longrun";
            run = ''
              #!/bin/sh
              exec ${sysCfg.package}/bin/hypridle
            '';
          };
        };
      }));
    };
  };

  config = mkIf anyUserEnabled {
    environment.systemPackages = [sysCfg.package];
  };
}
