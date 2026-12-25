{
  config,
  lib,
  ...
}: let
  cfg = config.neet.security.privileges;
in {
  imports = [
    ./sudo-rs.nix
    ./doas.nix
  ];

  options.neet.security.privileges = {
    backend = lib.mkOption {
      type = lib.types.enum ["sudo-rs" "doas"];
      default = "sudo-rs";
      description = "Privilege escalation backend implementation to use.";
    };

    wheelNeedsPassword = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to require a password for the wheel group.";
    };

    command = lib.mkOption {
      type = lib.types.str;
      description = "Absolute path to the privilege escalation wrapper that other modules should use.";
    };

    rules = lib.mkOption {
      type = with lib.types;
        listOf (submodule {
          options = {
            users = lib.mkOption {
              type = listOf (either str int);
              default = [];
              description = "List of usernames or UIDs to which the rule applies.";
            };
            groups = lib.mkOption {
              type = listOf (either str int);
              default = [];
              description = "List of group names or GIDs to which the rule applies.";
            };
            command = lib.mkOption {
              type = str;
              default = "ALL";
              description = "Absolute path of the allowed command (or \"ALL\").";
            };
            args = lib.mkOption {
              type = str;
              default = "";
              description = "Allowed arguments for the command (empty string means unrestricted, following the backend's behavior).";
            };
            runAs = lib.mkOption {
              type = str;
              default = "ALL";
              description = "Target user to run as (or \"ALL\").";
            };
            requirePassword = lib.mkOption {
              type = bool;
              default = true;
              description = "Whether to require password authentication when executing the command.";
            };
          };
        });
      default = [];
      description = "System-wide shared privilege escalation rules.";
    };
  };

  config = {
    # 選択されたバックエンドの PAM サービスを有効化するだけ（内容は pam.nix のデフォルトが使われる）
    neet.security.pam.services.${
      if cfg.backend == "sudo-rs"
      then "sudo"
      else "doas"
    } = {};
  };
}
