{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  sysCfg = config.neet.programs.idle.swayidle;

  # いずれかのユーザーで swayidle が選択されているか
  anyUserEnabled = any (u: u.programs.idle.backend == "swayidle") (attrValues config.neet.users);
in {
  options = {
    neet.programs.idle.swayidle = {
      package = mkOption {
        type = types.package;
        default = pkgs.swayidle;
        description = "使用する swayidle パッケージ";
      };
    };

    neet.users = mkOption {
      type = types.attrsOf (types.submodule ({
        name,
        config,
        ...
      }: let
        userIdleCfg = config.programs.idle;
        userCfg = config.programs.idle.swayidle;
        isEnabled = userIdleCfg.backend == "swayidle";
      in {
        options.programs.idle.swayidle = {
          args = mkOption {
            type = types.listOf types.str;
            default = ["-w"];
            example = [
              "-w"
              "timeout"
              "300"
              "swaylock -f"
              "before-sleep"
              "swaylock -f"
            ];
            description = "swayidle に渡すユーザー固有のコマンドライン引数リスト";
          };
        };

        config = mkIf isEnabled {
          # ★ partOf は指定せず、純粋なサービスとして定義
          s6.services.swayidle = {
            type = "longrun";
            run = ''
              #!/bin/sh
              exec ${sysCfg.package}/bin/swayidle ${escapeShellArgs userCfg.args}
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
