{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.virtualisation.qemu;

  netdevArgs = let
    fwdArgs =
      lib.concatMapStrings (
        f: ",hostfwd=${f.proto}::${toString f.hostPort}-:${toString f.guestPort}"
      )
      cfg.forwardPorts;
  in "user,id=net0${fwdArgs}";

  vmRunnerScript = pkgs.replaceVarsWith {
    src = ./run-vm.sh;
    replacements = {
      qemuBinary = "${pkgs.qemu_kvm}/bin/qemu-system-x86_64";
      qemuImgBinary = "${pkgs.qemu_kvm}/bin/qemu-img";
      ovmfCode = "${pkgs.OVMF.firmware}";
      ovmfVars = "${pkgs.OVMF.variables}";
      diskImage = "${config.system.build.diskImage}";
      memorySize = toString cfg.memorySize;
      cores = toString cfg.cores;
      inherit netdevArgs;
      enableGraphics =
        if cfg.graphics
        then "1"
        else "0";
      enableSharedStore =
        if cfg.sharedStore
        then "1"
        else "0";
      isPersistent =
        if cfg.persistent
        then "1"
        else "0";
      enableSharedConfig =
        if cfg.sharedConfig
        then "1"
        else "0";
      sourcePath = cfg.sharedConfigPath;
    };
    isExecutable = true;
    dontPatchShebangs = true;
  };
in {
  options.virtualisation.qemu = {
    enable = lib.mkEnableOption "Build this configuration as a QEMU test VM runner";

    forwardPorts = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          hostPort = lib.mkOption {
            type = lib.types.port;
            description = "Port to listen on on the host";
          };
          guestPort = lib.mkOption {
            type = lib.types.port;
            default = 22;
            description = "Target port on the guest (VM)";
          };
          proto = lib.mkOption {
            type = lib.types.enum ["tcp" "udp"];
            default = "tcp";
            description = "Protocol";
          };
        };
      });
      default = [];
      description = "List of port forwards from host to VM";
    };

    memorySize = lib.mkOption {
      type = lib.types.int;
      default = 2048;
      description = "VM memory in MiB";
    };
    cores = lib.mkOption {
      type = lib.types.int;
      default = 4;
      description = "Number of CPU cores for the VM";
    };
    graphics = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable GTK display output";
    };
    diskSize = lib.mkOption {
      type = lib.types.int;
      default = 4096;
      description = "Disk image size in MiB";
    };
    persistent = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "false: snapshot=on (ephemeral); true: save diff overlay locally for persistence";
    };
    sharedStore = lib.mkEnableOption "9p経由でホストのnix storeを共有";
    sharedConfig = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Share the host config directory at /etc/neet-os via 9p";
    };
    sharedConfigPath = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Shared directory path on the host";
    };
  };

  config = lib.mkIf cfg.enable {
    # ★ VM 有効化時に raw ディスクイメージビルダーを自動連動
    images.raw = {
      enable = lib.mkDefault true;
      diskSize = lib.mkDefault cfg.diskSize;
    };

    virtualisation.virtio.enable = lib.mkDefault true;
    boot.vt.enable = lib.mkDefault true;
    boot.serial.enable = lib.mkDefault true;
    boot.primaryConsole = lib.mkDefault "serial";

    boot.fileSystems."/etc/neet-os" = lib.mkIf cfg.sharedConfig {
      device = "neet_os_src";
      fsType = "9p";
      options = [
        "trans=virtio"
        "version=9p2000.L"
        "msize=1048576"
        "nofail"
      ];
    };

    system.build.vm = pkgs.stdenv.mkDerivation {
      name = "run-vm";
      buildCommand = ''
        mkdir -p $out/bin
        ln -s ${vmRunnerScript} $out/bin/run-vm
      '';
    };
  };
}
