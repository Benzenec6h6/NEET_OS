{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.neet-helper;
  inieet = pkgs.callPackage ../../pkgs/inieet {};

  adminDir = "/run/neet-admin";
  socketPath = "${adminDir}/sock";
  neetBin = "${inieet.neetHelper}/bin/neet";

  wrappedNeet = pkgs.symlinkJoin {
    name = "neet-wrapped";
    paths = [inieet.neetHelper];
    buildInputs = [pkgs.makeWrapper];
    postBuild = ''
      wrapProgram $out/bin/neet \
        --set NEET_ADMIN_SOCK "${socketPath}" \
        --set NEET_S6_SUDO "${pkgs.s6}/bin/s6-sudo" \
        --set NEET_ROM "${pkgs.rom}/bin/rom" \
        --set NEET_KEEP_DIRENV "${boolToString cfg.gc.keepDirenv}" \
        ${optionalString (cfg.flake != null) "--set NEET_FLAKE \"${cfg.flake}\""}
    '';
  };
in {
  options.programs.neet-helper = {
    enable = mkEnableOption "neet-helper (system management CLI with s6-sudo)";

    flake = mkOption {
      type = types.nullOr types.str;
      default = "/etc/neet-os";
      description = "Path to the default Flake repository";
    };

    allowedGroup = mkOption {
      type = types.str;
      default = "wheel";
      description = "Group names that allow system switching via neet-helper";
    };

    autoUpdate = {
      enable = mkEnableOption "periodic automatic system updates via snooze";

      operation = mkOption {
        type = types.enum ["switch" "boot"];
        default = "boot";
        description = "Whether to apply updates immediately (switch --yes) or on next boot (boot)";
      };

      args = mkOption {
        type = types.listOf types.str;
        default = ["-H4" "-s" "1d"];
        description = "Schedule arguments passed to snooze (daily at 04:00 with catch-up by default)";
      };
    };

    gc = {
      auto = {
        enable = mkEnableOption "periodic automatic garbage collection via snooze";

        args = mkOption {
          type = types.listOf types.str;
          default = ["-w1" "-H3" "-s" "7d"];
          description = "Schedule arguments passed to snooze (weekly Monday 03:00 with catch-up by default)";
        };

        generations = mkOption {
          type = types.nullOr types.str;
          default =
            if cfg.gc.keepGenerations != null
            then "+${toString cfg.gc.keepGenerations}"
            else null;
          defaultText = literalExpression ''if config.programs.neet-helper.gc.keepGenerations != null then "+''${toString config.programs.neet-helper.gc.keepGenerations}" else null'';
          description = "Generation retention argument passed to `neet os gc` (e.g. \"+5\" or \"30d\")";
        };
      };
      keepDirenv = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether to preserve nix-direnv environment caches during garbage collection.
          When false, stale/all direnv gcroots may be cleared before running GC.
        '';
      };

      keepGenerations = mkOption {
        type = types.nullOr types.int;
        default = 5;
        description = "The number of the latest system generation to retain during GC (if null, follow the specified number of days or delete all)";
      };
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [wrappedNeet];

    system.stateDirectories = [
      {
        path = adminDir;
        mode = "0750";
        user = "root";
        group = cfg.allowedGroup;
      }
    ];

    services.snooze.jobs =
      (optionalAttrs cfg.autoUpdate.enable {
        neet-autoupdate = {
          args = cfg.autoUpdate.args;
          service = {
            onSwitch = "never";
            dependencies = ["dns-online"];
          };
          command = ''
            export PATH="/run/wrappers/bin:/run/current-system/sw/bin:/run/current-system/bin:/bin:/sbin"
            export NIX_REMOTE="daemon"
            export HOME="/root"
            exec ${wrappedNeet}/bin/neet os ${
              if cfg.autoUpdate.operation == "switch"
              then "switch --yes"
              else "boot"
            }
          '';
        };
      })
      // (optionalAttrs cfg.gc.auto.enable {
        neet-autogc = {
          args = cfg.gc.auto.args;
          command = ''
            export PATH="/run/wrappers/bin:/run/current-system/sw/bin:/run/current-system/bin:/bin:/sbin"
            export NIX_REMOTE="daemon"
            export HOME="/root"
            exec ${wrappedNeet}/bin/neet os gc ${optionalString (cfg.gc.auto.generations != null) (escapeShellArg cfg.gc.auto.generations)}
          '';
        };
      });

    system.s6-rc.services.neet-admin-server = {
      type = "longrun";
      autoStart = true;
      onSwitch = "never";
      run = ''
        #!/bin/sh
        exec 2>&1

        export PATH="/run/wrappers/bin:/run/current-system/sw/bin:/run/current-system/bin:/bin:/sbin"
        export NIX_REMOTE="daemon"
        export HOME="/root"
        export NEET_ALLOWED_GROUP="${cfg.allowedGroup}"

        rm -f ${socketPath}

        exec ${pkgs.s6}/bin/s6-ipcserver -a 0666 ${socketPath} \
          ${pkgs.s6}/bin/s6-sudod ${neetBin} priv
      '';
    };
  };
}
