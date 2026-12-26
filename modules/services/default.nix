{...}: {
  imports = [
    ./nix-daemon.nix
    ./bluez.nix
    ./chrony.nix
    ./dbus.nix
    ./seatd.nix
    ./snooze.nix
    ./device-manager
    ./display-manager
    ./fcron.nix
    ./flatpak
    ./fstrim.nix
    ./fwupd.nix
    ./getty.nix
    ./sessiond
    ./sessiond-uaccess
    ./nvidia-powerd
    ./pipewire.nix
    ./rtkit.nix
    ./openssh.nix
    ./sshguard.nix
    ./syslog.nix
    ./upower.nix
  ];
}
