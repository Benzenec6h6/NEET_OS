{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.neet.security.wrappers;

  # 個々の Wrapper の型定義
  wrapperOpts = types.submodule {
    options = {
      source = mkOption {
        type = types.path;
        description = "Path to the original executable to wrap (e.g., \${pkgs.sudo-rs}/bin/sudo).";
      };
      setuid = mkOption {
        type = types.bool;
        default = false;
        description = "Whether to set the setuid (root) bit.";
      };
      setgid = mkOption {
        type = types.bool;
        default = false;
        description = "Whether to set the setgid bit.";
      };
      owner = mkOption {
        type = types.str;
        default = "root";
        description = "Owner of the binary.";
      };
      group = mkOption {
        type = types.str;
        default = "root";
        description = "Group of the binary.";
      };
      capabilities = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["cap_net_raw+ep" "cap_net_bind_service+ep"];
        description = "Linux capabilities (ambient capabilities) to grant.";
      };
    };
  };

  # Rust(etc_syncer / neet-activate) 側へ渡す JSON 構造への変換処理
  # wrappers.json の各エントリーをマップ
  wrappersJsonData =
    mapAttrsToList (name: w: {
      program = name; # /run/wrappers/bin/<program> となる名前
      source = toString w.source; # Nix store 上のオリジナルバイナリパス
      setuid = w.setuid;
      setgid = w.setgid;
      owner = w.owner;
      group = w.group;
      capabilities = w.capabilities;
    })
    cfg;
in {
  options.neet.security.wrappers = mkOption {
    type = types.attrsOf wrapperOpts;
    default = {};
    example = literalExpression ''
      {
        sudo = {
          source = "\${pkgs.sudo-rs}/bin/sudo";
          setuid = true;
          owner = "root";
          group = "root";
        };
        ping = {
          source = "\${pkgs.iputils}/bin/ping";
          capabilities = [ "cap_net_raw+ep" ];
        };
      }
    '';
    description = "Definitions of setuid and capability wrappers placed in /run/wrappers/bin";
  };

  config = mkIf (cfg != {}) {
    # Rust 側がパースするための設定ファイルを出力
    environment.etc."wrappers.json".text = builtins.toJSON wrappersJsonData;

    system.stateDirectories = [
      {
        path = "/run/wrappers/bin";
        mode = "0755";
        user = "root";
        group = "root";
      }
    ];
  };
}
