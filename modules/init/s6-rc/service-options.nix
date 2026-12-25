{lib, ...}: {
  isUser ? false,
  username ? null,
  home ? (
    if username != null
    then "/home/${username}"
    else null
  ),
}:
with lib;
  {
    name,
    config,
    ...
  }: let
    # 確実に文字列としてホームディレクトリを解決
    resolvedHome =
      if home != null
      then home
      else if username != null
      then "/home/${username}"
      else "/var/empty";
  in {
    options = {
      type = mkOption {
        type = types.enum ["longrun" "oneshot" "bundle"];
        description = "s6-rc Service Type (longrun / oneshot / bundle)";
      };
      run = mkOption {
        type = types.lines;
        default = "";
        description = "Startup script body for type = \"longrun\".";
      };
      up = mkOption {
        type = types.lines;
        default = "";
        description = "Startup script body for type = \"oneshot\".";
      };
      down = mkOption {
        type = types.lines;
        default = "";
        description = "Shutdown script body for type = \"oneshot\".";
      };
      dependencies = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "List of dependent services that should be started before this service";
      };
      notification-fd = mkOption {
        type = types.nullOr types.int;
        default = null;
        description = "The file descriptor number used for the longrun service's readiness notification (disabled if null)";
      };
      format = mkOption {
        type = types.enum ["execline" "sh"];
        default = "execline";
        description = "oneshot script language (execline or sh)";
      };
      autoStart = mkOption {
        type = types.bool;
        default = true;
        description = "Whether to start automatically at boot time or when a session begins (include in the top bundle)";
      };
      contents = mkOption {
        type = types.listOf types.str;
        default = [];
        description = ''
          Members when `type = “bundle”` (service names; if logging is enabled, the original names may be used).
          This is used when the bundle determines the members. To have members join the bundle, use `partOf`.
        '';
      };
      partOf = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "A list of bundles to which this service belongs. Intended for services with distributed components (e.g., graphical-session).";
      };

      envdirs = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "List of environment variable directories loaded by s6-envdir before startup";
      };

      onSwitch = mkOption {
        type = types.enum ["restart-if-changed" "always" "never"];
        default = "restart-if-changed";
        description = ''
          Behavior when switching.
          restart-if-changed: Restarts only when the definition changes
          always: Restarts every time (for convergent one-shot systems)
          never: Does not restart automatically. Changes are held and applied at the next restart
        '';
      };

      loadSecrets = mkOption {
        type = types.bool;
        default = false;
        description = "Automate Dependencies on and Loading of the Secret Decryption Service";
      };

      log = {
        enable = mkOption {
          type = types.bool;
          default = config.type == "longrun";
          defaultText = literalExpression ''config.type == "longrun"'';
          description = "Automatic Logger Generation Using s6-log";
        };
        user = mkOption {
          type = types.str;
          default =
            if isUser
            then username
            else "s6log";
          description = "The user running s6-log";
        };
        dirs = mkOption {
          type = types.listOf types.str;
          default =
            if isUser
            then ["${resolvedHome}/.local/state/log/${name}"]
            else ["/var/log/${name}"];
          description = "Log directory to be created in advance";
        };
        args = mkOption {
          type = types.listOf types.str;
          default = ["n10" "s1000000" "T" (head config.log.dirs)];
          description = "Arguments passed to s6-log";
        };
      };

      logRun = mkOption {
        type = types.nullOr types.lines;
        default = null;
        description = "Overwrite the entire “run” script in the logger";
      };
    };
  }
