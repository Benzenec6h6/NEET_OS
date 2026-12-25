# Commands

Reference for the commands you run directly on NEET_OS, plus the maintenance and setup scripts.

## Quick reference

| Command | Purpose | Notes |
| --- | --- | --- |
| `neet` (`neet-helper`) | Build, switch, diff, manage generations and GC | Newer unified CLI |
| `neet-rebuild` | Build, switch and update boot entries | Shell script version |
| `neet-gc` | Delete old generations, `nix-store --gc`, sync bootloader | Shell script version |
| `neet-install` | Install onto a new disk | `install.sh` |
| `neet-disk` | Format and mount disks, generate images | `system.build.diskTool` provides `neet-disk` |
| `neet-secret` | Decrypt and print age secrets | Rust CLI |
| `neet-secret-edit` | Decrypt, edit and re-encrypt `.age` secrets | Shell script |
| `neet-tpm-enroll` | Seal an age master key into TPM 2.0 NVRAM | Requires root |
| `esp-sync` | Sync kernels / UKIs to the ESP, sign and GC | Rust CLI |
| `neet-activate` | Boot-time initialization, switching and power operations | Rust CLI |
| `poweroff` / `reboot` | Power off / reboot | setuid wrappers for `neet-activate` |

---

## `neet` (`neet-helper`)

The CLI for everyday building, switching and generation management.

### `neet os switch`

Builds the system, shows the diff against the current configuration, then switches.

```text
neet os switch [FLAKE_PATH] [-y|--yes] [-f|--force] [-a|--attr <ATTR>]
```

| Argument / option | Description |
| --- | --- |
| `FLAKE_PATH` | Path to the target flake (default: `NEET_FLAKE`, or `/etc/neet-os` if unset) |
| `-y`, `--yes` | Switch without a confirmation prompt |
| `-f`, `--force` | Pass the force flag to the privileged switch |
| `-a`, `--attr <ATTR>` | Attribute to build |

### `neet os diff`

Only shows the difference between the build result and the current configuration.

```text
neet os diff [FLAKE_PATH] [-a|--attr <ATTR>]
```

### `neet os boot`

Builds the system and registers it as the generation for the next boot.

```text
neet os boot [FLAKE_PATH] [-a|--attr <ATTR>]
```

### `neet os list`

Lists the generations of the system profile.

```text
neet os list
```

### `neet os gc`

Deletes old generations and runs garbage collection.

```text
neet os gc [GENERATIONS] [--keep-direnv <BOOL>]
```

| Argument / option | Description |
| --- | --- |
| `GENERATIONS` | Number of generations or days to keep, or generation numbers to delete (default: `+5`) |
| `--keep-direnv <BOOL>` | Protect `nix-direnv` development environment caches (default: `NEET_KEEP_DIRENV`, or `true` if unset) |

> `neet priv` is an internal subcommand called by `neet-admin-server`. You normally do not run it directly.

---

## `neet-rebuild`

A script that builds the flake's `packages.x86_64-linux.default`, then updates the profile and bootloader and switches the running system.

```text
neet-rebuild <switch|boot|build> [flake-path]
```

| Argument / variable | Description |
| --- | --- |
| `switch` / `boot` / `build` | `build` only builds. `boot` also updates the profile and bootloader. `switch` additionally switches live when it is safe |
| `flake-path` | Path to the target flake (default: `/etc/neet-os`) |
| `FORCE=1` | Switch live even if `/run/booted-system/neet.json` differs from the new `neet.json` |

On `switch`, in addition to `neet-activate switch "$CORE"`, it runs `s6-rc-update` if both `/run/s6-rc` and `$CORE/s6-rc` exist.

---

## `neet-gc`

A script that deletes old system profile generations, runs `nix-store --gc` and syncs the bootloader (`install-bootloader`) in one step.

```text
neet-gc [TARGET_GENS]
```

| Argument | Description |
| --- | --- |
| `TARGET_GENS` | Value passed to `nix-env --delete-generations` (default: `+5`) |

Examples:

```text
neet-gc +5      # Keep the latest 5 generations
neet-gc 30d     # Delete generations older than 30 days
neet-gc 12 13   # Delete generations 12 and 13
```

---

## `neet-install`

An installer script that initializes and mounts a new disk, copies `toplevel`, creates the first profile generation and installs the bootloader in a `chroot`. On exit, a `trap` unmounts the pseudo filesystems and mount points.

```text
neet-install --flake <uri#host> --device <DEV> [--mount-point <DIR>]
```

| Option | Description |
| --- | --- |
| `--flake <uri#host>` | Flake URI to install (required) |
| `--device <DEV>` | Target block device, e.g. `/dev/sdX`, `/dev/nvmeXn1` (required) |
| `--mount-point <DIR>` | Temporary mount point (default: `/mnt`) |

---

## `neet-disk`

Formats and mounts disks and generates disk images according to `disk-plan.json`.

`system.build.diskTool` (`neet-disk`), generated from a host configuration, is a wrapper with that host's `disk-plan.json` and the `PATH` for the required tools built in. With this wrapper, the `<plan.json>` argument is not needed.

### `format`

Partitions and formats a disk. Without `--yes` it is a dry run: it changes nothing and only prints the commands it would run.

```text
neet-disk format [--disk NAME] [--device DEV] [--yes] [--force]
```

| Option | Description |
| --- | --- |
| `--disk NAME` | Disk to operate on when multiple disks are defined |
| `--device DEV` | Override `device` in `plan.json` (required when `device = null`) |
| `--yes` | Actually apply the changes (dry run if omitted) |
| `--force` | Continue even if existing filesystem or partition table signatures are found |

### `mount`

Mounts all filesystems in `plan.json` under `<root>`, including LUKS unlocking and hierarchical mounting of btrfs subvolumes. The boot-time reset (`resetOnBoot`) is disabled, so it can be used as a non-destructive mount for installation or rescue.

```text
neet-disk mount <root> [--disk NAME --device DEV]
```

| Argument / option | Description |
| --- | --- |
| `<root>` | Root directory to mount under (e.g. `/mnt`) |
| `--disk NAME` | Name of the disk to override |
| `--device DEV` | Override `device` in `plan.json` |

### `image`

Generates a disk image file from `plan.json`.

```text
neet-disk image --out FILE --size-m N [--disk NAME] --tree DIR [--tree DIR]... [--work DIR]
```

| Option | Description |
| --- | --- |
| `--out FILE` | Output image path |
| `--size-m N` | Image size (MiB) |
| `--disk NAME` | Target disk name |
| `--tree DIR` | Directory tree to copy into the image (repeatable) |
| `--work DIR` | Working directory (a temporary directory is created if omitted) |

---

## `neet-secret`

An age-based secret management tool. It decrypts with an SSH host key or TPM 2.0.

### `neet-secret decrypt`

Decrypts the secrets listed in the manifest into the output directory.

```text
neet-secret decrypt [OPTIONS]
```

| Option | Description |
| --- | --- |
| `-m`, `--manifest <PATH>` | Manifest JSON path (default: `/etc/secrets-manifest.json`) |
| `-k`, `--key <PATH>` | SSH private key path (default: `/var/lib/sshd/ssh_host_ed25519_key`) |
| `--tpm` | Decrypt with TPM 2.0 instead of an SSH key |
| `--tpm-nv-index <INDEX>` | TPM NV index (decimal or `0x...`) |
| `--tpm-pub-key <PATH>` | TPM public key path |
| `-o`, `--out-dir <PATH>` | Output directory (default: `/run/secrets`) |

### `neet-secret print`

Decrypts a single secret file and prints it. Either `--tpm` or `--key` is required.

```text
neet-secret print <FILE> (--tpm | -k|--key <PATH>) [--tpm-nv-index <INDEX>] [--tpm-pub-key <PATH>]
```

---

## `neet-secret-edit`

Decrypts an `.age` secret file into temporary storage (`/dev/shm` if writable, otherwise `$TMPDIR` / `/tmp`), opens it in an editor, then re-encrypts and saves it. The temporary file is removed on exit with `shred -u` (falling back to `rm -f`).

```text
neet-secret-edit [-i <identity_file>] [-r <recipient_key>...] [--no-trim] <target.age>
```

| Option / variable | Description |
| --- | --- |
| `-i`, `--identity <FILE>` | Private key used for decryption (default: `NEET_SECRET_IDENTITY`, or the value set in Nix if unset) |
| `-r`, `--recipient <KEY>` | Recipient public key added to the default list (repeatable) |
| `--no-trim` | Do not strip the trailing newline, even for single-line secrets |
| `EDITOR` | Editor to use (default: `vim`) |

If the private key file is not found when decrypting an existing file, it automatically uses `neet-secret print --tpm`, provided `/dev/tpmrm0` and `neet-secret` are available.

---

## `neet-tpm-enroll`

An initial setup script that seals the private key of a new age master key pair into TPM 2.0 NVRAM (requires root).

```text
neet-tpm-enroll
```

Fixed settings:

| Item | Value |
| --- | --- |
| `TPM2TOOLS_TCTI` | `device:/dev/tpmrm0` |
| NV index | `0x01500000` (128 bytes) |
| Policy | `PolicyAuthorize` + `PolicyPCR` (`sha256:7`) |
| Public key used | `/var/lib/sbctl/keys/tpm-pcr.pub.pem` |

After running it, add the printed `age1...` public key to `neet.security.secrets.editor.publicKeys`.

---

## `esp-sync`

Syncs kernels / initrds or UKIs to the ESP (EFI System Partition), and handles Secure Boot signing, TPM PCR 11 prediction signing and GC of old generations.

```text
esp-sync [OPTIONS] <boot-dir>
```

| Argument / option | Description |
| --- | --- |
| `<boot-dir>` | ESP mount point to sync |
| `--profiles <DIR>` | Generation profile directory |
| `--key <db.key>` | Private key for Secure Boot signing |
| `--cert <db.crt>` | Certificate for Secure Boot signing |
| `--tpm-key <KEY>` | Private key for PCR 11 prediction signing |
| `--tpm-pub <PEM>` | Public key for PCR 11 prediction signing |
| `--max-generations <N>` | Maximum number of generations to keep (1 or more) |
| `--gc-only` | Only delete files of old generations |

---

## `neet-activate`

The binary that performs boot-time initialization and switches the running system. It is normally called by the boot process, `neet os switch` or `neet-rebuild`.

```text
neet-activate <core>
neet-activate switch <core> [--keep-booted-kernel-bound]
neet-activate poweroff
neet-activate reboot
```

| Invocation | Description |
| --- | --- |
| `<core>` | Boot-time initialization (`/etc` sync, mounts, generation links, state, wrappers, modules, firmware, network, user s6-rc) |
| `switch <core>` | Live switching (`--keep-booted-kernel-bound` keeps `/lib/modules` and firmware of the running kernel) |
| `poweroff` / `reboot` | Power off or reboot (also runnable directly as `poweroff` / `reboot` through setuid wrappers) |
