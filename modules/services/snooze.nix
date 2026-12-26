{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.snooze;

  jobOpts = {name, ...}: {
    options = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether to enable this snooze job";
      };

      args = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["-H0" "-s" "1d"];
        description = ''
          Arguments passed directly to snooze (e.g. ["-H0" "-s" "1d"] or ["-w1" "-H0" "-s" "7d"]).
          -v and -t <stateDir>/<name> are added automatically.
          Note: duration suffixes supported by snooze are m, h, d (not w).
        '';
      };

      command = mkOption {
        type = types.lines;
        description = "Shell command executed when the schedule triggers";
      };

      service = mkOption {
        type = types.attrsOf types.anything;
        default = {};
        example = {
          onSwitch = "never";
          dependencies = ["dns-online"];
        };
        description = "Extra attributes merged into the generated s6-rc service";
      };

      retryDelay = mkOption {
        type = types.ints.unsigned;
        default = 60;
        description = "Seconds to sleep after a failure before letting s6-supervise restart snooze";
      };

      serviceName = mkOption {
        type = types.str;
        default = "snooze-${name}";
        description = "s6-rc service name generated for this job";
      };
    };
  };

  enabledJobs = filterAttrs (_: j: j.enable) cfg.jobs;

  mkJobService = name: job: let
    timefile = "${cfg.stateDir}/${name}";

    # 本体スクリプトを別ファイルに分けることで、if 条件内でも set -eu を確実に効かせる
    jobScript = pkgs.writeShellScript "snooze-cmd-${name}" ''
      set -eu
      ${job.command}
    '';

    # 成功時のみ timefile を更新。service-options.nix に finish が無いため失敗時のバックオフもここで行う
    runner = pkgs.writeShellScript "snooze-run-${name}" ''
      set -u
      if ${jobScript}; then
        ${pkgs.coreutils}/bin/touch ${escapeShellArg timefile}
        exit 0
      else
        rc=$?
        echo "snooze job '${name}' failed with exit code $rc; retrying in ${toString job.retryDelay}s" >&2
        ${optionalString (job.retryDelay > 0) "${pkgs.coreutils}/bin/sleep ${toString job.retryDelay}"}
        exit "$rc"
      fi
    '';
  in {
    name = job.serviceName;
    value = mkMerge [
      {
        type = "longrun";
        autoStart = mkDefault true; # job.service で上書き可能
        partOf = ["snooze-jobs"];

        # exec で snooze に置換することで、s6-svc -a (SIGALRM) による即時実行が効く
        run = ''
          #!${pkgs.runtimeShell}
          exec 2>&1
          exec ${cfg.package}/bin/snooze -v -t ${escapeShellArg timefile} ${escapeShellArgs job.args} ${runner}
        '';
        dependencies = optional (config.services.chrony.enable or false) "chrony";
      }
      job.service
    ];
  };
in {
  options.services.snooze = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Global switch for all declared snooze jobs (does nothing if no jobs are enabled)";
    };

    package = mkOption {
      type = types.package;
      default = pkgs.snooze;
      description = "snooze package to use";
    };

    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/snooze";
      description = "Directory storing per-job timefiles";
    };

    jobs = mkOption {
      type = types.attrsOf (types.submodule jobOpts);
      default = {};
      description = "Declarative periodic jobs executed via snooze and supervised by s6-rc";
    };
  };

  config = mkIf (cfg.enable && enabledJobs != {}) {
    system.stateDirectories = [
      {
        path = cfg.stateDir;
        mode = "0755";
        user = "root";
        group = "root";
      }
    ];

    # snooze -n での動作確認用
    environment.systemPackages = [cfg.package];

    system.s6-rc.services = mapAttrs' mkJobService enabledJobs;
  };
}
