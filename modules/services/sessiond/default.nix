{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.services.sessiond;

  format = pkgs.formats.toml {};
  configFile = format.generate "sessiond.toml" cfg.settings;
in {
  options.services.sessiond = {
    enable = lib.mkEnableOption "sessiond daemon";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.sessiond;
      defaultText = lib.literalExpression "pkgs.sessiond";
      description = "The package to use for sessiond.";
    };

    debug = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to enable debug logging.";
    };

    settings = lib.mkOption {
      type = format.type;
      default = {};
      description = "sessiond configuration.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [cfg.package];

    system.stateDirectories = [
      {
        path = "/var/lib/sessiond";
        mode = "0700";
      }
    ];

    system.cgroups = [
      {path = "/sys/fs/cgroup/system/sessiond";}
    ];

    # D-Bus ポリシーの登録
    services.dbus.enable = true;
    services.dbus.packages = [cfg.package];

    # 電源管理コマンド (NEET_OS の neet-activate に向ける)
    services.sessiond.settings.power = {
      reboot = lib.mkDefault ["/bin/reboot"];
      poweroff = lib.mkDefault ["/bin/poweroff"];
    };

    # s6-rc サービス定義
    system.s6-rc.services.sessiond = {
      type = "longrun";
      onSwitch = "never";
      dependencies = ["dbus"];
      notification-fd = 3;

      run = ''
        #!/bin/sh
        echo $$ > /sys/fs/cgroup/system/sessiond/cgroup.procs

        export RUST_LOG="${
          if cfg.debug
          then "debug,daemon=trace"
          else "info"
        }"
        export LOG_LEVEL="${
          if cfg.debug
          then "debug"
          else "info"
        }"

        exec ${pkgs.s6}/bin/s6-notify-fd-from-socket -3 3 \
          ${lib.getExe' cfg.package "sessiond"} --config ${configFile} --log-target stderr
      '';
    };
  };
}
