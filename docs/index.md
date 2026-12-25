# NEET_OS

NEET_OS is a minimal Nix-based operating system built with s6-rc and a set of Rust tools (`inieet`).

Rather than gluing together external modules, it aims to cover everything from daily operation to rescue with a single coherent design. The name `inieet` is a blend of `init` and `neet`: I originally planned to write a Rust `init` for stage 1. That turned out to be unnecessary, and the name is all that is left of the idea.

## Components

- **Disk provisioning and mounting** (`modules/disks`, `neet-disk`, `neet-mount`)
  Derives `disk-plan.json`, `boot.fileSystems` and LUKS settings from the partition declarations, and handles formatting, image generation and non-destructive mounting.
- **Impermanence** (`modules/filesystems/impermanence.nix`, `neet-mount`)
  Built-in `resetOnBoot`, which moves btrfs subvolumes aside and recreates them at boot.
- **Secure Boot, UKI, TPM2 and secrets** (`neet-uki`, `esp-sync`, `neet-secret`)
  Integrates EFI signing, PCR 11 signature prediction and age-based secret decryption.
- **System and user services** (`s6-rc`, `neet-activate`)
  Synchronizes system and user s6-rc services, `/etc`, state directories and wrappers in one step.

## Documentation

- [Commands](commands.html): CLI tools for daily operation, disks, secrets and maintenance
- [Options](options.html): reference for the module options under `modules/`
- [Search](search.html): search across the documentation and options
