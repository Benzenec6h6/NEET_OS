{
  config,
  pkgs,
  lib,
  ...
}:
with lib; let
  cfg = config.networking.iwd;
  format = pkgs.formats.ini {};
in {
  options.networking.iwd = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to enable iwd (Wireless Daemon) as a system service";
    };

    package = mkOption {
      type = types.package;
      default = pkgs.iwd;
      defaultText = literalExpression "pkgs.iwd";
      description = "iwd package to use";
    };

    debug = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to enable debug logging";
    };

    settings = mkOption {
      type = format.type;
      default = {};
      description = "iwd configuration (see iwd.config(5))";
    };
  };

  config = mkIf cfg.enable {
    networking.iwd.settings = {
      General = {
        # iwd 内蔵の DHCP クライアントを有効化
        EnableNetworkConfiguration = mkDefault true;
      };

      Network = {
        # resolvconf が有効なら openresolv と自動連携させる
        NameResolvingService =
          if config.networking.resolvconf.enable
          then "resolvconf"
          else "none";
      };
    };

    # iwctl コマンド等を一般環境で利用可能にする
    environment.systemPackages = [cfg.package];

    # /etc/iwd/main.conf の生成
    environment.etc."iwd/main.conf".source = format.generate "main.conf" cfg.settings;

    # D-Bus のポリシーファイルを配置
    services.dbus.packages = [cfg.package];

    # 接続プロファイル用ディレクトリの作成
    system.stateDirectories = [
      {
        path = "/var/lib/iwd";
        mode = "0700";
      }
    ];

    # s6-rc: longrun サービス定義
    system.s6-rc.services.iwd = {
      type = "longrun";
      dependencies =
        optional config.services.dbus.enable "dbus"
        ++ optional config.services.deviceManagerEnable "device-manager"
        ++ optional (config.system.s6-rc.services ? sysctl) "sysctl"
        ++ optional (config.system.s6-rc.services ? resolvconf) "resolvconf";

      run = ''
        #!/bin/sh

        # 1. resolvconf を iwd が呼び出せるように PATH を通す
        export PATH="${makeBinPath (optional config.networking.resolvconf.enable config.networking.resolvconf.package)}:$PATH"

        # 2. iwd をフォアグラウンドで起動 (iwd はデフォルトでフォアグラウンド実行)
        exec ${cfg.package}/libexec/iwd${optionalString cfg.debug " -d"}
      '';
    };
  };
}
