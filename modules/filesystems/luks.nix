{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.boot.initrd.luks;

  stage1TpmPubKey =
    if espMount != null
    then "${espMount}/EFI/Linux/tpm-pcr.pub.pem"
    else config.neet.security.secrets.tpmPublicKey;

  hasTpmUnlock = any (dev: dev.keySecret != null) (attrValues cfg.devices);

  espMount =
    if config.boot.fileSystems ? "/boot"
    then "/boot"
    else if config.boot.fileSystems ? "/efi"
    then "/efi"
    else null;
  rawEspDev =
    if espMount != null
    then config.boot.fileSystems.${espMount}.device
    else "";
  espDev =
    if hasPrefix "PARTUUID=" rawEspDev
    then "/dev/disk/by-partuuid/${toLower (removePrefix "PARTUUID=" rawEspDev)}"
    else if hasPrefix "UUID=" rawEspDev
    then "/dev/disk/by-uuid/${toLower (removePrefix "UUID=" rawEspDev)}"
    else if hasPrefix "LABEL=" rawEspDev
    then "/dev/disk/by-label/${removePrefix "LABEL=" rawEspDev}"
    else if hasPrefix "PARTLABEL=" rawEspDev
    then "/dev/disk/by-partlabel/${removePrefix "PARTLABEL=" rawEspDev}"
    else rawEspDev;

  deviceOpts = {name, ...}: {
    options = {
      name = mkOption {
        type = types.str;
        default = name;
        description = "Mapper name (/dev/mapper/<name>)";
      };
      device = mkOption {
        type = types.str;
        example = "/dev/disk/by-partuuid/xxxx";
        description = "Path to the underlying encrypted device (e.g. /dev/disk/by-*)";
      };
      keyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Path to the keyfile (null to prompt for passphrase on TTY)";
      };
      allowDiscards = mkOption {
        type = types.bool;
        default = true;
        description = "Whether to enable SSD TRIM (discard)";
      };
      extraOpenArgs = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Extra arguments passed to cryptsetup open";
      };
      keySecret = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Name of the neet.secrets entry used for unlocking (e.g. 'luks-root-key')";
      };
    };
  };

  unlockCommands = concatStringsSep "\n" (
    mapAttrsToList (_: dev: let
      args =
        optional dev.allowDiscards "--allow-discards"
        ++ optional (dev.keyFile != null) "--key-file ${dev.keyFile}"
        ++ dev.extraOpenArgs;
      argsStr = concatStringsSep " " args;

      # keySecret が指定されている場合の解錠ブロック
      tpmUnlockScript = let
        secretPath = "/etc/secrets/${dev.keySecret}.age";
      in ''
        echo "NEET OS Stage 1: Attempting TPM 2.0 unlock for ${dev.name}..."
        echo "NEET OS Stage 1: Checking TPM devices: $(ls -d /dev/tpm* 2>/dev/null || echo 'NONE')"

        if [ ! -f "${secretPath}" ]; then
            echo "NEET OS Stage 1: [ERROR] Secret file ${secretPath} not found in initrd!"
        fi

        _esp_mounted=0
        ${optionalString (espMount != null) ''
          _esp_timeout=50
          while [ ! -b "${espDev}" ] && [ $_esp_timeout -gt 0 ]; do
              sleep 0.1
              _esp_timeout=$((_esp_timeout - 1))
          done
          if [ -b "${espDev}" ]; then
              mkdir -p "${espMount}"
              if mount -t vfat -o ro,nodev,nosuid,noexec "${espDev}" "${espMount}"; then
                  _esp_mounted=1
              else
                  echo "NEET OS Stage 1: [WARNING] Failed to mount ESP ${espDev} at ${espMount}"
              fi
          else
              echo "NEET OS Stage 1: [WARNING] ESP device ${espDev} did not appear in time"
          fi
        ''}

        _unlock_ok=0
        if [ -f "${secretPath}" ] && /bin/neet-secret print \
            --tpm \
            --tpm-pub-key ${escapeShellArg stage1TpmPubKey} \
            "${secretPath}" \
            | cryptsetup open ${argsStr} --key-file - "${dev.device}" "${dev.name}"; then
            _unlock_ok=1
        fi

        if [ "$_esp_mounted" -eq 1 ]; then
            umount "${espMount}" || true
        fi

        if [ "$_unlock_ok" -eq 1 ]; then
            echo "NEET OS Stage 1: Successfully unlocked ${dev.name} with TPM 2.0!"
        else
            echo "NEET OS Stage 1: TPM unlock failed. Falling back to passphrase..."
            cryptsetup open ${argsStr} "${dev.device}" "${dev.name}" \
                || die "Failed to unlock LUKS device ${dev.device}"
        fi
      '';

      # 従来のパスフレーズ/キーファイル手動入力ブロック
      manualUnlockScript = ''
        echo "NEET OS Stage 1: Unlocking LUKS device ${dev.name} (${dev.device})..."
        cryptsetup open ${argsStr} "${dev.device}" "${dev.name}" \
            || die "Failed to unlock LUKS device ${dev.device}"
      '';
    in ''
      # --- Device: ${dev.name} ---
      echo "NEET OS Stage 1: Waiting for LUKS device ${dev.device}..."
      _luks_timeout=100
      while [ ! -b "${dev.device}" ] && [ $_luks_timeout -gt 0 ]; do
          sleep 0.1
          _luks_timeout=$((_luks_timeout - 1))
      done

      if [ ! -b "${dev.device}" ]; then
          die "LUKS device ${dev.device} did not appear in time!"
      fi

      if [ ! -e "/dev/mapper/${dev.name}" ]; then
          ${
        if dev.keySecret != null
        then tpmUnlockScript
        else manualUnlockScript
      }
      fi
    '')
    cfg.devices
  );
in {
  options.boot.initrd.luks = {
    devices = mkOption {
      type = types.attrsOf (types.submodule deviceOpts);
      default = {};
      description = "LUKS devices to unlock in Stage 1";
    };
  };

  options.boot.initrd.supportedFilesystems.luks = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to enable LUKS inside initrd";
    };

    packages = mkOption {
      type = with types; listOf package;
      default = [];
      description = "LUKS-related packages to include in initrd (e.g. cryptsetup)";
    };
  };

  # （念のため Stage 2 側も btrfs と揃えておく）
  options.boot.supportedFilesystems.luks = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to enable LUKS on the system";
    };

    packages = mkOption {
      type = with types; listOf package;
      default = [];
      description = "LUKS-related packages to include on the system";
    };
  };

  config = mkIf (cfg.devices != {}) {
    # 1. build-initrd.sh 経由で cryptsetup 静的バイナリを組み込む
    boot.initrd.supportedFilesystems.luks = {
      enable = true;
      packages = [pkgs.pkgsStatic.cryptsetup];
    };

    # 2. 必要なカーネルモジュール（暗号アルゴリズムと device-mapper）
    boot.initrd.availableKernelModules = [
      "dm_mod"
      "cryptd"
      "aesni_intel"
      "xts"
      "cbc"
      "sha256"
      "sha512"
      "crypto_engine"
      "encrypted_keys"
      "trusted"
      "dm_crypt"
    ];

    boot.initrd.supportedFilesystems.vfat.enable = mkIf hasTpmUnlock true;

    # 3. mdev.conf に dm デバイス用のパーミッションを追加
    boot.initrd.mdevd.rules = ''
      dm-[0-9].* 0:0 660
    '';

    services.mdevd.rules = ''
      dm-[0-9].* 0:0 660
    '';

    # 4. stage1.sh に埋め込む文字列
    system.build.luksUnlockCommands = unlockCommands;
  };
}
