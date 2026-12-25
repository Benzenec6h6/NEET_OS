{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.networking.dnsOnline;

  waitScript = pkgs.writeShellScript "wait-for-dns" ''
    export PATH="${lib.makeBinPath [
      pkgs.unixtools.getent
      pkgs.coreutils
    ]}:$PATH"

    TIMEOUT=${toString cfg.timeout}
    echo "wait-dns: waiting for DNS resolution via '${cfg.targetHost}' ($TIMEOUT s max)..."

    while [ "$TIMEOUT" -gt 0 ]; do
      # libc の getent hosts で直接名前解決をテスト
      if getent hosts "${cfg.targetHost}" >/dev/null 2>&1; then
        echo "wait-dns: DNS is ready!"
        exit 0
      fi

      sleep 1
      TIMEOUT=$((TIMEOUT - 1))
    done

    echo "wait-dns: timeout waiting for DNS (continuing boot anyway)."
    # オフライン起動を止めないため、タイムアウトしても exit 0 で抜ける
    exit 0
  '';
in {
  options.networking.dnsOnline = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Synchronization service waiting until DNS name resolution works";
    };

    targetHost = mkOption {
      type = types.str;
      default = "one.one.one.one";
      description = "Hostname used for reachability (name resolution) checks";
    };

    timeout = mkOption {
      type = types.int;
      default = 15;
      description = "Maximum timeout in seconds while waiting for DNS reachability";
    };
  };

  config = mkIf cfg.enable {
    system.s6-rc.services.dns-online = {
      type = "oneshot";
      format = "sh";
      # ★ dhcpcd 直書きをやめ、先ほど定義した networking バンドルを待つ！
      dependencies = optional (config.system.s6-rc.services ? networking) "networking";
      autoStart = true;
      up = "${waitScript}";
    };
  };
}
