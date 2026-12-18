{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.boot.secureBoot;
in {
  options.boot.secureBoot = {
    enable = lib.mkEnableOption "Secure Boot signing and enforcement for NEET OS";

    keyPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sbctl/keys/db/db.key";
      description = "セキュアブート秘密鍵 (db.key) のパス";
    };

    certPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sbctl/keys/db/db.pem";
      description = "セキュアブート証明書 (db.pem) のパス";
    };

    # TPM ポリシー署名用の専用鍵ペア
    tpmPolicyKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sbctl/keys/tpm-pcr.key";
      description = "TPM PolicyAuthorize 署名用秘密鍵 (RSA 2048) のパス";
    };

    tpmPolicyPubPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sbctl/keys/tpm-pcr.pub.pem";
      description = "TPM PolicyAuthorize 検証用公開鍵 (PEM) のパス";
    };
  };

  config = lib.mkIf cfg.enable {
    # セキュアブートが有効なら、自動的に UKI を有効化する
    boot.uki.enable = lib.mkDefault true;

    assertions = [
      {
        assertion = config.boot.uki.enable;
        message = "Secure Boot requires UKI (boot.uki.enable = true) to protect initrd and cmdline from tampering.";
      }
    ];

    # 署名ツールと鍵管理ツールをシステムに導入
    environment.systemPackages = [
      pkgs.sbctl
      pkgs.sbsigntool
      pkgs.openssl
    ];

    system.stateDirectories = [
      {
        path = "/var/lib/sbctl/keys";
        mode = "0700";
        user = "root";
        group = "root";
      }
    ];
  };
}
