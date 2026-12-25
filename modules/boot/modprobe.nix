{
  config,
  pkgs,
  lib,
  ...
}:
with lib; let
  cfg = config.boot.modprobe;

  # Contents of the generated modprobe configuration
  modprobeConfigText = ''
    # Generated declaratively by NEET_OS

    # --- Blacklisted Modules ---
    ${concatMapStringsSep "\n" (name: "blacklist ${name}") cfg.blacklist}

    # --- Extra Configuration (options, alias, etc.) ---
    ${cfg.extraConfig}
  '';

  # Nix store file to be copied into the initrd
  modprobeConfigFile = pkgs.writeText "50-neet.conf" modprobeConfigText;
in {
  options.boot.modprobe = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Whether to enable declarative modprobe.d configuration.";
    };

    blacklist = mkOption {
      # Accepts either a list [ "nouveau" ] or an attribute set { nouveau = true; }
      type = with types;
        coercedTo (listOf str) (enabledList: genAttrs enabledList (_: true)) (attrsOf bool);
      default = {};
      example = ["nouveau" "pcspkr"];
      description = "Kernel modules to blacklist from being automatically loaded.";
      apply = modules: attrNames (filterAttrs (_: v: v) modules);
    };

    extraConfig = mkOption {
      type = types.lines;
      default = "";
      example = ''
        options nvidia-drm modeset=1
        options snd-hda-intel power_save=1
      '';
      description = "Additional configuration text for modprobe.d (options, aliases, etc.).";
    };

    copyToInitrd = mkOption {
      type = types.bool;
      default = true;
      description = "Whether to include the modprobe configuration in Stage 1 (initrd).";
    };
  };

  config = mkIf cfg.enable {
    # 1. Generate /etc/modprobe.d/ for Stage 2
    environment.etc."modprobe.d/50-neet.conf".text = modprobeConfigText;

    # 2. Inject the same configuration into Stage 1 (initrd) to prevent early loading of e.g. nouveau
    boot.initrd.extraContents = mkIf cfg.copyToInitrd [
      {
        source = modprobeConfigFile;
        target = "/etc/modprobe.d/50-neet.conf";
      }
    ];

    # 3. Set the handler the kernel calls to load modules on demand
    #    bin_setup.rs guarantees that /bin/modprobe exists
    boot.kernel.sysctl = {
      "kernel.modprobe" = mkDefault "/bin/modprobe";
    };

    system.build.modprobeConfigFile = modprobeConfigFile;
  };
}
