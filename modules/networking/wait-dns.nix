{
  lib,
  pkgs,
  ...
}:
with lib; let
  # 名前解決を試みるドメイン（Flathub や汎用的なドメイン）
  checkHost = "dl.flathub.org";

  waitScript = pkgs.writeShellScript "wait-for-dns" ''
    export PATH="${lib.makeBinPath [
      pkgs.unixtools.getent
      pkgs.coreutils
    ]}:$PATH"

    TIMEOUT=15
    echo "wait-dns: waiting for DNS resolution ($TIMEOUT s max)..."

    while [ "$TIMEOUT" -gt 0 ]; do
      # 名前解決できるか libc の getent で直接確認
      if getent hosts "${checkHost}" >/dev/null 2>&1; then
        echo "wait-dns: DNS is ready!"
        exit 0
      fi

      sleep 1
      TIMEOUT=$((TIMEOUT - 1))
    done

    echo "wait-dns: timeout waiting for DNS (continuing boot anyway)."
    # オフライン時でも OS 起動を完全に停止させないため exit 0
    exit 0
  '';
in {
  system.s6-rc.services.dns-online = {
    type = "oneshot";
    format = "sh";
    # dhcpcd や iwd が動き出した後にチェックを開始する
    dependencies = ["dhcpcd"];
    autoStart = true;
    up = "${waitScript}";
  };
}
