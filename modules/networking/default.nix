{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.networking;
in {
  imports = [
    ./dhcpcd.nix
    ./iwd.nix
    ./nftables.nix
    ./resolvconf.nix
    ./wait-dns.nix
  ];

  options.networking = {
    hostName = mkOption {
      type = types.str;
      default = "neet";
      description = "System hostname";
    };

    upInterfaces = mkOption {
      type = types.listOf types.str;
      default = ["lo"];
      description = "List of network interface names to bring up automatically on boot";
      example = ["lo" "eth0"];
    };
  };

  config = {
    # 1. /etc/hostname
    environment.etc."hostname".text = mkDefault "${cfg.hostName}\n";

    # 2. /etc/hosts (名前解決の警告や SSH のタイムアウトを防ぐため追加)
    environment.etc."hosts".text = mkDefault ''
      127.0.0.1 localhost ${cfg.hostName}
      ::1       localhost ${cfg.hostName}
    '';

    environment.etc."network/up_interfaces".text =
      concatStringsSep "\n" cfg.upInterfaces + "\n";

    environment.etc."protocols".source = "${pkgs.iana-etc}/etc/protocols";

    # 3. s6-rc: カーネルにホスト名を反映する oneshot サービス
    system.s6-rc.services.hostname = {
      type = "oneshot";
      format = "sh";
      up = ''
        printf '%s' "${cfg.hostName}" > /proc/sys/kernel/hostname
      '';
      down = "";
    };

    system.s6-rc.services.networking = {
      type = "bundle";
      contents =
        ["hostname"]
        ++ optional (config.networking.nftables.enable or false) "nftables"
        ++ optional (config.networking.dhcpcd.enable or false) "dhcpcd"
        ++ optional (config.networking.iwd.enable or false) "iwd";
    };
  };
}
