{
  config,
  pkgs,
  lib,
  ...
}:
with lib; let
  cfg = config.neet.secrets;
  secCfg = config.neet.security.secrets;

  editorScriptText =
    replaceStrings
    ["@defaultPublicKeys@" "@defaultIdentity@"]
    [
      (concatMapStringsSep " " escapeShellArg secCfg.editor.publicKeys)
      (escapeShellArg secCfg.editor.defaultIdentity)
    ]
    (builtins.readFile ./neet-secret-edit.sh);

  # runtimeInputs を使って堅牢なパッケージにする
  secretEditorPkg = pkgs.writeShellApplication {
    name = "neet-secret-edit";

    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.vim
    ];

    checkPhase = "";
    text = editorScriptText;
  };

  tpmEnrollPkg = pkgs.writeShellApplication {
    name = "neet-tpm-enroll";

    runtimeInputs = with pkgs; [
      tpm2-tools
      age
      coreutils
      gnugrep
      util-linux # mount, umount 用
    ];

    text = builtins.readFile ./neet-tpm-enroll.sh;
  };

  # 8進数文字列 ("0400", "0644" など) を 10進数整数 (256, 420 など) に変換するヘルパー
  octalToDecimal = str: let
    cleanStr = removePrefix "0o" (removePrefix "0" (toString str));
    chars = stringToCharacters (
      if cleanStr == ""
      then "0"
      else cleanStr
    );
    digitMap = {
      "0" = 0;
      "1" = 1;
      "2" = 2;
      "3" = 3;
      "4" = 4;
      "5" = 5;
      "6" = 6;
      "7" = 7;
    };
    step = acc: c:
      acc
      * 8
      + (
        digitMap.${c}
        or (throw "neet-secrets: Invalid octal character '${c}' in mode '${toString str}'")
      );
  in
    foldl' step 0 chars;

  # 各シークレットの定義スキーマ
  secretOpts = {name, ...}: {
    options = {
      file = mkOption {
        type = types.path;
        description = "Path to the encrypted .age file (e.g., relative path within the repository).";
      };

      inInitrd = mkOption {
        type = types.bool;
        default = false;
        description = "Whether to include this secret in the Stage 1 initrd (before LUKS unlocking).";
      };

      path = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Absolute path where the decrypted plaintext file will be placed.
          Defaults to `/run/secrets/by-name/<name>` if null.
        '';
      };

      owner = mkOption {
        type = types.str;
        default = "root";
        description = "Owner username (or UID) of the decrypted plaintext file.";
      };

      group = mkOption {
        type = types.str;
        default = "root";
        description = "Owner group name (or GID) of the decrypted plaintext file.";
      };

      mode = mkOption {
        type = types.either types.str types.int;
        default = "0400";
        description = "File permissions (e.g., \"0400\", \"0640\").";
      };

      env = {
        service = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Target s6-rc service name to apply s6-envdir to.";
        };

        var = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Environment variable name to inject (e.g., 'DATABASE_PASSWORD').";
        };
      };
    };
  };

  runtimeJson = pkgs.writeText "secrets-runtime.json" (builtins.toJSON {
    binary = "${secCfg.package}/bin/neet-secret";
    backend = secCfg.backend;
    identity_path = secCfg.identityPath;
    tpm_pub_key = secCfg.tpmPublicKey;
    out_dir = "/run/secrets";
  });

  # (inInitrd = true のものは Stage 1 用なので、Stage 2 のマニフェストからは除外しても構いませんが、含んでいても問題ありません)
  manifestJson = pkgs.writeText "secrets-manifest.json" (builtins.toJSON {
    secrets =
      mapAttrsToList (name: s: {
        inherit name;
        encrypted_file = "${s.file}";
        owner = s.owner;
        group = s.group;
        mode =
          if isInt s.mode
          then s.mode
          else octalToDecimal s.mode;
        path = s.path;
        env =
          if s.env.service != null && s.env.var != null
          then {
            service = s.env.service;
            var = s.env.var;
          }
          else null;
      })
      (filterAttrs (_: s: !s.inInitrd) cfg);
  });
in {
  options = {
    # 各シークレットの定義 (元のまま secretOpts を渡すだけ)
    neet.secrets = mkOption {
      type = types.attrsOf (types.submodule secretOpts);
      default = {};
      example = literalExpression ''
        {
          "luks-root-key" = {
            file = ./secrets/luks-root.age;
            inInitrd = true;
          };
          "db-password" = {
            file = ./secrets/db-pass.age;
            owner = "postgres";
            group = "postgres";
            env = {
              service = "postgresql";
              var = "POSTGRES_PASSWORD";
            };
          };
        }
      '';
      description = "Secrets to manage and decrypt with neet-secret.";
    };

    # シークレット管理機能全体のグローバル設定
    neet.security.secrets = {
      enable = mkOption {
        type = types.bool;
        default = cfg != {};
        description = "Whether to enable secret decryption via neet-secret.";
      };

      tools = {
        enable = mkOption {
          type = types.bool;
          default = false;
          description = "Whether to install management CLI tools such as neet-secret-edit and neet-tpm-enroll.";
        };
      };

      backend = mkOption {
        type = types.enum ["ssh" "tpm2"];
        default = "ssh";
        description = "Key source used for decryption (ssh: SSH host key, tpm2: TPM 2.0 NVRAM).";
      };

      # backend = "ssh" の場合に使用
      identityPath = mkOption {
        type = types.str;
        default = "/var/lib/sshd/ssh_host_ed25519_key";
        description = "Path to the SSH private key used when backend = 'ssh'.";
      };

      package = mkOption {
        type = types.package;
        default = config.system.build.neetSecret;
        defaultText = literalExpression "config.system.build.neetSecret";
        description = "Package providing the neet-secret binary.";
      };

      tpmPublicKey = mkOption {
        type = types.str;
        default = "/var/lib/sbctl/keys/tpm-pcr.pub.pem";
        description = "Path to the RSA public key used for PolicyAuthorize verification when backend = 'tpm2'.";
      };

      editor = {
        # 暗号化の受信者として登録する公開鍵リスト
        publicKeys = mkOption {
          type = types.listOf types.str;
          default = [];
          example = [
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5..." # 開発者の SSH 鍵
            "age1ql3z7hjyfk5pw7k9..." # TPM 用の age 公開鍵
          ];
          description = "List of recipient public keys included when encrypting secrets.";
        };

        # 開発者が手元で復号するために使う秘密鍵のデフォルトパス
        defaultIdentity = mkOption {
          type = types.str;
          default = "$HOME/.ssh/id_ed25519";
          description = "Default path to the private key used for local decryption when editing secrets.";
        };
      };
    };
  };

  config = mkMerge [
    # ① 復号サービス本体 (シークレットが定義されている、または明示的に enable の時だけ動く)
    (mkIf secCfg.enable {
      assertions =
        mapAttrsToList (name: s: {
          assertion = (s.env.service != null) == (s.env.var != null);
          message = "neet.secrets.${name}: env.service and env.var must either both be set or both be null.";
        })
        cfg;

      environment.etc."secrets-manifest.json".source = manifestJson;
      environment.etc."secrets-runtime.json".source = runtimeJson;

      system.s6-rc.services.secrets = {
        type = "oneshot";
        format = "sh";
        autoStart = true;
        onSwitch = "never";
        dependencies = optional (secCfg.backend == "ssh" && (config.services.openssh.enable or false)) "sshd-prepare";

        up =
          if secCfg.backend == "tpm2"
          then ''
            ${secCfg.package}/bin/neet-secret decrypt \
              --manifest /etc/secrets-manifest.json \
              --tpm \
              --tpm-pub-key ${escapeShellArg secCfg.tpmPublicKey} \
              --out-dir /run/secrets
          ''
          else ''
            if [ -s "${secCfg.identityPath}" ]; then
              ${secCfg.package}/bin/neet-secret decrypt \
                --manifest /etc/secrets-manifest.json \
                --key ${escapeShellArg secCfg.identityPath} \
                --out-dir /run/secrets
            else
              echo "neet-secret: [warning] SSH host key ${secCfg.identityPath} not found. Skipping secret decryption."
            fi
          '';

        down = "";
      };
    })

    # ② CLI ツール群 (復号サービス有効時、または明示的に tools.enable = true の時に導入)
    (mkIf (secCfg.enable || secCfg.tools.enable) {
      environment.systemPackages = [secretEditorPkg tpmEnrollPkg];
    })
  ];
}
