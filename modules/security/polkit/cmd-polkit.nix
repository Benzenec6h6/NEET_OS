{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  sysPolkitCfg = config.neet.security.polkit;

  anyUserEnabled = any (u: u.security.polkit.agent == "cmd-polkit") (attrValues config.neet.users);
in {
  options = {
    # ─── ユーザーごとの設定・s6 サービス ───
    neet.users = mkOption {
      type = types.attrsOf (types.submodule ({
        name,
        config,
        ...
      }: let
        userPolkitCfg = config.security.polkit;
        userCfg = config.security.polkit.cmdPolkit;
        isEnabled = userPolkitCfg.agent == "cmd-polkit";
        servicePath = makeBinPath userCfg.extraPackages;
      in {
        options.security.polkit.cmdPolkit = {
          command = mkOption {
            type = types.str;
            default = "fuzzel --dmenu --password";
            example = "fuzzel --dmenu --password";
            description = "Command line executed when user '${name}' is prompted for a password";
          };

          extraPackages = mkOption {
            type = types.listOf types.package;
            default = [];
            example = literalExpression "[ pkgs.fuzzel ]";
            description = "Packages required by command (injected safely only into this service's PATH)";
          };
        };

        config = mkIf isEnabled {
          s6.services.cmd-polkit = {
            type = "longrun";
            autoStart = false;
            run = ''
              #!${pkgs.runtimeShell}
              ${optionalString (userCfg.extraPackages != []) ''
                export PATH="${servicePath}:$PATH"
              ''}
              exec ${pkgs.s6}/bin/s6-envdir -I "$XDG_RUNTIME_DIR/env" \
                ${getExe pkgs.cmd-polkit} -s -c ${escapeShellArg userCfg.command}
            '';
          };
        };
      }));
    };
  };

  config = mkIf (sysPolkitCfg.enable && anyUserEnabled) {
    environment.systemPackages = [pkgs.cmd-polkit];
  };
}
