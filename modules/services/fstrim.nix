{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.fstrim;
in {
  options.services.fstrim = {
    enable = mkEnableOption "periodic fstrim (discard unused blocks on SSDs/NVMe)";

    package = mkOption {
      type = types.package;
      default = pkgs.util-linux;
      description = "Package providing the fstrim command";
    };

    args = mkOption {
      type = types.listOf types.str;
      default = ["-w1" "-H0" "-s" "7d"];
      example = ["-H0" "-s" "1d"];
      description = ''
        Schedule arguments passed to snooze.
        Default runs weekly (Monday 00:00) and catches up on next boot if missed.
        Note: duration suffixes supported by snooze are m, h, d (not w).
      '';
    };

    extraArgs = mkOption {
      type = types.listOf types.str;
      default = ["-av"];
      description = "Command-line arguments passed to fstrim (-av: all mounts, verbose output)";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [cfg.package];

    services.snooze.jobs.fstrim = {
      args = cfg.args;
      command = ''
        exec ${cfg.package}/bin/fstrim ${escapeShellArgs cfg.extraArgs}
      '';
    };
  };
}
