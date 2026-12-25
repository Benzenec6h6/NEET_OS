{
  config,
  lib,
  ...
}: {
  options.boot = {
    # 1. Display (virtual terminal)
    vt = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to enable the virtual terminal (VT) console.";
      };

      consoles = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [1];
        example = [1 2 3];
        description = "List of virtual terminal numbers to enable (/dev/tty<N>).";
      };
    };

    # 2. Debugging (serial)
    serial = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to enable the serial console (e.g. /dev/ttyS*).";
      };

      device = lib.mkOption {
        type = lib.types.str;
        default = "ttyS0";
        description = "Serial console device name.";
      };

      speed = lib.mkOption {
        type = lib.types.int;
        default = 115200;
        description = "Serial baud rate.";
      };
    };

    # 3. Primary console
    primaryConsole = lib.mkOption {
      type = lib.types.enum ["vt" "serial"];
      default =
        if config.boot.serial.enable
        then "serial"
        else "vt";
      description = "Primary output for kernel messages (dmesg) and Stage 1.";
    };
  };
}
