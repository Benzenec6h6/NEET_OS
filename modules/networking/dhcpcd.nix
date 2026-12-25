{
  config,
  pkgs,
  lib,
  ...
}:
with lib; let
  cfg = config.networking.dhcpcd;

  # dhcpcd.conf 用の key-value フォーマッタ
  format = let
    format' = pkgs.formats.keyValue {
      listToValue = v: concatMapStringsSep "," toString v;
      mkKeyValue = k: v:
        if v == true
        then k
        else "${k} ${toString v}";
    };
  in {
    type = format'.type;
    generate = name: value: format'.generate name (filterAttrs (_: v: v != false) value);
  };
in {
  options.networking.dhcpcd = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Whether to enable dhcpcd as a system service";
    };

    package = mkOption {
      type = types.package;
      default = pkgs.dhcpcd.override {
        withUdev = false; # mdevd 環境なので udev プラグインを無効化する！
      };
      defaultText = literalExpression "pkgs.dhcpcd.override { withUdev = false; }";
      description = "dhcpcd package to use";
    };

    debug = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to enable debug logging";
    };

    extraArgs = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Extra arguments passed to dhcpcd";
    };

    settings = mkOption {
      type = types.submodule {
        freeformType = format.type;
        options = {
          broadcast = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Request replies via broadcast";
          };
          duid = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Use DHCP Unique Identifier (DUID)";
          };
          ipv4only = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Configure IPv4 only";
          };
          ipv6only = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = "Configure IPv6 only";
          };
        };
      };
      default = {};
      description = "dhcpcd.conf configuration";
    };

    configFile = mkOption {
      type = types.path;
      default = format.generate "dhcpcd.conf" (filterAttrs (_: v: v != null) cfg.settings);
      description = "Generated dhcpcd.conf";
    };
  };

  config = mkIf cfg.enable {
    networking.dhcpcd.extraArgs = [
      "-B" # フォアグラウンドで実行（s6-rc longrun 必須）
      "-f"
      (toString cfg.configFile)
    ];

    networking.dhcpcd.settings = {
      # DHCPサーバーに要求するオプション
      option = [
        "domain_name_servers"
        "domain_name"
        "domain_search"
        "host_name"
        "classless_static_routes"
        "ntp_servers"
        "interface_mtu"
      ];

      nohook = "lookup-hostname";

      # ループバックや仮想インターフェースは無視
      denyinterfaces = [
        "lo"
        "tap*"
        "tun*"
        "virbr*"
        "vnet*"
        "wlan*"
      ];

      debug = cfg.debug;
    };

    environment.systemPackages = [cfg.package];

    system.stateDirectories = [
      {
        path = "/var/lib/dhcpcd";
        mode = "0750";
        user = "root";
        group = "root";
      }
    ];

    # s6-rc: longrun サービス
    system.s6-rc.services.dhcpcd = {
      type = "longrun";
      dependencies =
        optional config.services.deviceManagerEnable "device-manager"
        ++ optional config.services.syslog.enable "syslog"
        ++ optional (config.system.s6-rc.services ? sysctl) "sysctl"
        ++ optional (config.system.s6-rc.services ? resolvconf) "resolvconf";

      run = ''
        #!/bin/sh
        # 1. DHCP に必須なカーネルモジュールを確実にロード
        ${pkgs.pkgsStatic.kmod}/bin/modprobe af_packet 2>/dev/null || ${pkgs.pkgsStatic.kmod}/bin/modprobe packet 2>/dev/null || true

        # 2. resolvconf へのパスを通す
        export PATH="${makeBinPath (optional config.networking.resolvconf.enable config.networking.resolvconf.package)}:$PATH"

        # 3. 余計な設定ファイルは一旦読ませず、フォアグラウンド(-B)で実行
        #exec ${getExe cfg.package} -B
        exec ${getExe cfg.package} ${escapeShellArgs cfg.extraArgs}
      '';
    };
  };
}
