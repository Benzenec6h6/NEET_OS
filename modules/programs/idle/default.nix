{
  config,
  lib,
  ...
}:
with lib; {
  imports = [
    ./hypridle.nix
    ./swayidle.nix
  ];

  options.neet.users = mkOption {
    type = types.attrsOf (types.submodule ({
      name,
      config,
      ...
    }: let
      idleCfg = config.programs.idle;
    in {
      options.programs.idle = {
        backend = mkOption {
          type = types.enum ["hypridle" "swayidle" "none"];
          default = "none";
          description = "Idle daemon backend to use";
        };
      };

      config = {
        # idle バンドル側が contents でメンバーを管理
        s6.services.idle = {
          type = "bundle";
          partOf = ["graphical-session"];
          contents =
            {
              hypridle = ["hypridle"];
              swayidle = ["swayidle"];
              none = [];
            }.${
              idleCfg.backend
            };
        };
      };
    }));
  };
}
