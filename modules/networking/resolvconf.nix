{
  config,
  pkgs,
  lib,
  ...
}:
with lib; let
  cfg = config.networking.resolvconf;

  listToValue = concatMapStringsSep " " (generators.mkValueStringDefault {});

  # resolvconf.conf 用の key-value フォーマッタ
  format =
    (pkgs.formats.keyValue {inherit listToValue;})
    // {
      generate = name: value: let
        transformedValue =
          mapAttrs (
            key: val:
              if isList val
              then "'" + listToValue val + "'"
              else if isBool val
              then boolToString val
              else toString val
          )
          value;
      in
        pkgs.writeText name (generators.toKeyValue {} transformedValue);
    };
in {
  options.networking.resolvconf = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Whether to enable automatic /etc/resolv.conf arbitration via openresolv";
    };

    package = mkOption {
      type = types.package;
      default = pkgs.openresolv.overrideAttrs (_: {
        configurePhase = ''
          cat > config.mk <<EOF
          PREFIX=$out
          SYSCONFDIR=/etc
          SBINDIR=$out/sbin
          LIBEXECDIR=$out/libexec/resolvconf
          VARDIR=/run/resolvconf
          MANDIR=$out/share/man
          RESTARTCMD=""
          EOF
        '';
      });
      defaultText = literalExpression "pkgs.openresolv";
      description = "openresolv package to use";
    };

    settings = mkOption {
      type = format.type;
      default = {};
      description = "resolvconf.conf settings (see resolvconf.conf(5))";
    };
  };

  config = mkIf cfg.enable {
    # デフォルトの resolvconf 設定
    networking.resolvconf.settings = {
      interface_order = [
        "lo"
        "lo[0-9]"
      ];
      resolv_conf = "/etc/resolv.conf";
    };

    # /etc/resolvconf.conf の生成
    environment.etc."resolvconf.conf".source = format.generate "resolvconf.conf" cfg.settings;

    # resolvconf コマンドをシステムで使えるようにする
    # （後で iwd や dhcpcd から呼び出せるようになります）
    environment.systemPackages = [cfg.package];

    system.stateDirectories = [
      {
        path = "/run/resolvconf";
        mode = "0755";
        user = "root";
        group = "root";
      }
    ];

    # s6-rc: 起動時に resolvconf -u を叩いて初期状態を反映する oneshot サービス
    system.s6-rc.services.resolvconf = {
      type = "oneshot";
      up = "${getExe cfg.package} -u";
      down = "";
    };
  };
}
