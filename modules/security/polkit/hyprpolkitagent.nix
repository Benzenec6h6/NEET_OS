{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  sysPolkitCfg = config.neet.security.polkit;
  sysAgentCfg = config.neet.security.polkit.hyprpolkitagent;

  anyUserEnabled = any (u: u.security.polkit.agent == "hyprpolkitagent") (attrValues config.neet.users);
in {
  options = {
    # ─── システム共通設定 ───
    neet.security.polkit.hyprpolkitagent = {
      package = mkOption {
        type = types.package;
        default = pkgs.hyprpolkitagent;
        description = "hyprpolkitagent package to use";
      };
    };

    # ─── ユーザーごとの設定・s6 サービス ───
    neet.users = mkOption {
      type = types.attrsOf (types.submodule ({
        name,
        config,
        ...
      }: let
        userPolkitCfg = config.security.polkit;
        userCfg = config.security.polkit.hyprpolkitagent;
        isEnabled = userPolkitCfg.agent == "hyprpolkitagent";
      in {
        options.security.polkit.hyprpolkitagent = {
          package = mkOption {
            type = types.package;
            default = sysAgentCfg.package;
            description = "hyprpolkitagent package to use for user '${name}'";
          };
        };

        config = mkIf isEnabled {
          # ★ partOf は指定せず、バンドルの contents から参照させる
          s6.services.hyprpolkitagent = {
            type = "longrun";
            autoStart = false;
            run = ''
              #!${pkgs.runtimeShell}
              exec ${pkgs.s6}/bin/s6-envdir -I "$XDG_RUNTIME_DIR/env" ${userCfg.package}/libexec/hyprpolkitagent
            '';
          };
        };
      }));
    };
  };

  config = mkIf (sysPolkitCfg.enable && anyUserEnabled) {
    environment.systemPackages = [sysAgentCfg.package];
  };
}
