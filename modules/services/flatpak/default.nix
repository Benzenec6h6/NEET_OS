{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.flatpak;

  # 1. Spec（あるべき姿）を JSON として生成
  manifestJson = pkgs.writeText "flatpak-manifest.json" (builtins.toJSON {
    packages = cfg.packages;
  });

  # 2. 外部 .sh に依存バイナリの PATH を通して実行可能にするラッパー
  syncScript = pkgs.writeShellScript "flatpak-managed-sync" ''
    export PATH="${lib.makeBinPath [
      cfg.package
      pkgs.jq
      pkgs.coreutils
      pkgs.gnused
      pkgs.gnugrep
    ]}:$PATH"

    exec bash ${./flatpak-managed-sync.sh}
  '';
in {
  options.services.flatpak = {
    enable = mkEnableOption "Flatpak application sandboxing and distribution framework";

    package = mkOption {
      type = types.package;
      default = pkgs.flatpak;
      description = "Flatpak package to use";
    };

    packages = mkOption {
      type = types.listOf types.str;
      default = [];
      example = [
        "com.usebottles.bottles"
        "com.spotify.Client"
        "com.discordapp.Discord"
      ];
      description = "List of Flatpak application IDs to maintain declaratively on the system";
    };

    update = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether to enable periodic automatic updates for system Flatpak apps via snooze";
      };

      args = mkOption {
        type = types.listOf types.str;
        default = ["-H0" "-s" "1d"];
        description = "Schedule arguments passed to snooze (daily at 00:00 with catch-up by default)";
      };
    };
  };

  config = mkIf cfg.enable {
    xdg.icons.enable = mkDefault true;

    environment.systemPackages = [
      cfg.package
      pkgs.bubblewrap
      pkgs.xdg-user-dirs
    ];

    # Spec を /etc に配置（neet-activate switch で即同期される）
    environment.etc."flatpak/manifest.json".source = manifestJson;

    services.dbus.packages = [cfg.package];

    system.stateDirectories = [
      {
        path = "/var/lib/flatpak";
        mode = "0755";
        user = "root";
        group = "root";
      }
      {
        path = "/var/tmp";
        mode = "1777";
        user = "root";
        group = "root";
      }
    ];

    environment.etc."profile.d/flatpak.sh".text = ''
      if [ -z "$XDG_DATA_DIRS" ]; then
        XDG_DATA_DIRS="/usr/local/share:/usr/share"
      fi
      export XDG_DATA_DIRS="/var/lib/flatpak/exports/share:$HOME/.local/share/flatpak/exports/share:$XDG_DATA_DIRS"
    '';

    # 定期更新 (snooze)
    # ※ アプリ自体の更新はここが担当し、宣言リストとの整合性は Reconciler が担当
    services.snooze.jobs.flatpak-update = mkIf cfg.update.enable {
      args = cfg.update.args;
      services.dependencies = [
        "dbus"
        "dns-online"
      ];
      command = ''
        exec ${cfg.package}/bin/flatpak update -y --noninteractive
      '';
    };

    # 収束（Reconciliation）エンジン
    # 起動時および s6-rc update / trigger 時に走る
    system.s6-rc.services.flatpak-managed-sync = {
      type = "oneshot";
      format = "sh";
      dependencies = [
        "dbus"
        "dns-online"
      ];
      autoStart = true;
      onSwitch = "always";
      up = "${syncScript}";
    };
  };
}
