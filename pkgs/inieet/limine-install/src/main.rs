//! limine-install
//!
//! UEFI bootloader installer for NEET OS (Limine).
//! - Generates /boot/limine.conf atomically
//! - When Secure Boot is enabled, enrolls config hash into BOOTX64.EFI via `limine enroll-config`
//!   and signs it with sbsign (with composite hash caching)
//! - Idempotently registers Limine into UEFI NVRAM via neet_core::uefi

use neet_core::{atomic, generation, uefi};
use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

const LIMINE_NVRAM_LABEL: &str = "Limine Bootloader";

struct Opts {
    boot_dir: PathBuf,
    limine_pkg: PathBuf,
    key: Option<PathBuf>,
    cert: Option<PathBuf>,
    timeout: u32,
    max_generations: Option<usize>,
}

fn err(msg: String) -> io::Error {
    io::Error::new(io::ErrorKind::Other, msg)
}

fn parse_args() -> Result<Opts, String> {
    let mut args = env::args().skip(1);
    let mut boot_dir = None;
    let mut limine_pkg = None;
    let mut key = None;
    let mut cert = None;
    let mut timeout = 5;
    let mut max_generations = None;

    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--key" => {
                key = Some(PathBuf::from(args.next().ok_or("missing value for --key")?));
            }
            "--cert" => {
                cert = Some(PathBuf::from(
                    args.next().ok_or("missing value for --cert")?,
                ));
            }
            "--timeout" => {
                let val = args.next().ok_or("missing value for --timeout")?;
                timeout = val
                    .parse::<u32>()
                    .map_err(|e| format!("invalid value for --timeout: {e}"))?;
            }
            "--max-generations" => {
                let val = args.next().ok_or("missing value for --max-generations")?;
                let n = val
                    .parse::<usize>()
                    .map_err(|e| format!("invalid value for --max-generations: {e}"))?;
                if n > 0 {
                    max_generations = Some(n);
                }
            }
            s if !s.starts_with('-') => {
                if boot_dir.is_none() {
                    boot_dir = Some(PathBuf::from(s));
                } else if limine_pkg.is_none() {
                    limine_pkg = Some(PathBuf::from(s));
                } else {
                    return Err(format!("unexpected positional argument '{s}'"));
                }
            }
            _ => return Err(format!("unexpected argument '{arg}'")),
        }
    }

    let boot_dir = boot_dir
        .ok_or("usage: limine-install [--key <key>] [--cert <cert>] [--timeout <sec>] [--max-generations <N>] <boot-dir> <limine-pkg>")?;
    let limine_pkg = limine_pkg
        .ok_or("usage: limine-install [--key <key>] [--cert <cert>] [--timeout <sec>] [--max-generations <N>] <boot-dir> <limine-pkg>")?;

    Ok(Opts {
        boot_dir,
        limine_pkg,
        key,
        cert,
        timeout,
        max_generations,
    })
}

fn hex_encode(bytes: &[u8; 32]) -> String {
    let mut s = String::with_capacity(64);
    for b in bytes {
        use std::fmt::Write;
        let _ = write!(s, "{:02x}", b);
    }
    s
}

/// coreutils の b2sum を使って limine.conf の BLAKE2b (512-bit / 128 hex chars) を計算
fn compute_conf_b2sum(conf_path: &Path) -> io::Result<String> {
    let output = Command::new("b2sum")
        .arg(conf_path)
        .output()
        .map_err(|e| err(format!("failed to run 'b2sum': {e}")))?;

    if !output.status.success() {
        return Err(err(format!("b2sum failed on {}", conf_path.display())));
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    let hash = stdout
        .split_whitespace()
        .next()
        .ok_or_else(|| err("empty output from b2sum".into()))?;

    Ok(hash.to_string())
}

/// Limine EFI バイナリを準備（enroll-config + 署名）して配置
fn install_limine_binary(
    boot_dir: &Path,
    limine_pkg: &Path,
    conf_path: &Path,
    key: Option<&Path>,
    cert: Option<&Path>,
) -> io::Result<()> {
    let efi_boot_dir = boot_dir.join("EFI/BOOT");
    fs::create_dir_all(&efi_boot_dir)?;

    let src_efi = limine_pkg.join("share/limine/BOOTX64.EFI");
    let dest_efi = efi_boot_dir.join("BOOTX64.EFI");
    let hash_file = efi_boot_dir.join("BOOTX64.EFI.hash");

    if !src_efi.exists() {
        return Err(err(format!(
            "source Limine binary not found at {}",
            src_efi.display()
        )));
    }

    let src_hash = hex_encode(&atomic::sha256_file(&src_efi)?);
    let signing_pair =
        neet_core::secureboot::resolve_signing_pair(key, cert, Some("limine-install"));

    if let Some((key_path, cert_path)) = signing_pair {
        let cert_hash = hex_encode(&atomic::sha256_file(cert_path)?);
        let conf_b2sum = compute_conf_b2sum(conf_path)?;

        // キャッシュトークン: Limine 原本 + 証明書 + limine.conf の全ハッシュを含む
        let expected_cache = format!("{src_hash} signed:{cert_hash} conf:{conf_b2sum}");

        if dest_efi.exists() && hash_file.exists() {
            if let Ok(cached) = fs::read_to_string(&hash_file) {
                if cached.trim() == expected_cache {
                    println!("limine-install: BOOTX64.EFI is up to date (enrolled & signed)");
                    return Ok(());
                }
            }
        }

        println!(
            "limine-install: enrolling config hash and signing {}",
            dest_efi.display()
        );

        let tmp_efi = atomic::tmp_sibling(&dest_efi);
        let signed_efi = tmp_efi.with_extension("signed");
        let _ = fs::remove_file(&tmp_efi);
        let _ = fs::remove_file(&signed_efi);

        // 1. 原本を一時ファイルにコピー
        fs::copy(&src_efi, &tmp_efi)?;

        // 2. limine enroll-config の実行
        let limine_bin = limine_pkg.join("bin/limine");
        let cmd_bin = if limine_bin.exists() {
            limine_bin
        } else {
            PathBuf::from("limine")
        };

        let enroll_status = Command::new(&cmd_bin)
            .args(["enroll-config", tmp_efi.to_str().unwrap(), &conf_b2sum])
            .status()
            .map_err(|e| {
                let _ = fs::remove_file(&tmp_efi);
                err(format!("failed to execute 'limine enroll-config': {e}"))
            })?;

        if !enroll_status.success() {
            let _ = fs::remove_file(&tmp_efi);
            return Err(err(format!(
                "limine enroll-config failed with status: {enroll_status}"
            )));
        }

        // 3. sbsign で署名
        let sign_status = Command::new("sbsign")
            .arg("--key")
            .arg(key_path)
            .arg("--cert")
            .arg(cert_path)
            .arg("--output")
            .arg(&signed_efi)
            .arg(&tmp_efi)
            .status()
            .map_err(|e| {
                let _ = fs::remove_file(&tmp_efi);
                let _ = fs::remove_file(&signed_efi);
                err(format!("failed to execute 'sbsign': {e}"))
            })?;

        let _ = fs::remove_file(&tmp_efi);

        if !sign_status.success() {
            let _ = fs::remove_file(&signed_efi);
            return Err(err(format!("sbsign failed for {}", dest_efi.display())));
        }

        // 4. アトミック配置とキャッシュ書き出し
        fs::rename(&signed_efi, &dest_efi)?;
        atomic::sync_parent(&dest_efi)?;
        atomic::atomic_write(&hash_file, expected_cache.as_bytes(), 0o644)?;
    } else {
        // セキュアブート無効（未署名配置）
        println!("limine-install: installing unsigned {}", dest_efi.display());
        neet_core::secureboot::install_and_sign_efi_cached(
            &src_efi,
            &dest_efi,
            None,
            None,
            Some("limine-install"),
        )?;
    }

    Ok(())
}

fn main() -> io::Result<()> {
    let opts = parse_args().map_err(err)?;

    if !opts.boot_dir.exists() {
        return Err(err(format!(
            "boot directory does not exist: {}",
            opts.boot_dir.display()
        )));
    }

    println!(
        "limine-install: target boot dir = {}",
        opts.boot_dir.display()
    );

    // 1. プロファイルから世代を取得し limine.conf を【先に】生成
    let (generations, _skipped) =
        generation::list_limited(Path::new(generation::PROFILES), opts.max_generations)?;
    if generations.is_empty() {
        eprintln!("limine-install: no generations found in /nix/var/nix/profiles");
        return Ok(());
    }

    let conf_path = opts.boot_dir.join("limine.conf");
    generate_limine_conf(&opts.boot_dir, &conf_path, &generations, opts.timeout)?;

    // 2. limine.conf のハッシュを enroll して署名・配置
    install_limine_binary(
        &opts.boot_dir,
        &opts.limine_pkg,
        &conf_path,
        opts.key.as_deref(),
        opts.cert.as_deref(),
    )?;

    // 3. UEFI NVRAM へ Limine を登録 (未登録時のみ)
    register_nvram_if_needed(&opts.boot_dir)?;

    println!("limine-install: Limine setup completed successfully");
    Ok(())
}

/// limine.conf のアトミック生成
fn generate_limine_conf(
    boot_dir: &Path,
    conf_path: &Path,
    generations: &[generation::Generation],
    timeout: u32,
) -> io::Result<()> {
    let mut conf = String::new();
    conf.push_str(&format!("timeout: {}\n\n", timeout));

    let mut entry_count = 0usize;
    for r#gen in generations {
        let Some(spec) = r#gen.bootspec()? else {
            continue;
        };

        if spec.uki.is_some() {
            if !boot_dir.join("EFI/Linux").join(r#gen.uki_name()).exists() {
                eprintln!(
                    "limine-install: warning: EFI/Linux/{} missing on ESP, skipping generation {}",
                    r#gen.uki_name(),
                    r#gen.number
                );
                continue;
            }
        } else if !boot_dir.join("kernels").join(r#gen.kernel_name()).exists() {
            eprintln!(
                "limine-install: warning: kernels/{} missing on ESP, skipping generation {}",
                r#gen.kernel_name(),
                r#gen.number
            );
            continue;
        }

        let is_latest = entry_count == 0;
        let title = if is_latest {
            format!("/NEET OS (Generation {} - Current)", r#gen.number)
        } else {
            format!("/NEET OS (Generation {})", r#gen.number)
        };
        entry_count += 1;

        if spec.uki.is_some() {
            let uki_path = format!("boot():/EFI/Linux/{}", r#gen.uki_name());
            conf.push_str(&format!("{title}\n"));
            conf.push_str("    protocol: efi_chainload\n");
            conf.push_str(&format!("    image_path: {uki_path}\n\n"));
        } else {
            let kernel_path = format!("boot():/kernels/{}", r#gen.kernel_name());
            let cmdline = format!("init={} {}", spec.init, spec.kernel_params.join(" "));

            conf.push_str(&format!("{title}\n"));
            conf.push_str("    protocol: linux\n");
            conf.push_str(&format!("    kernel_path: {kernel_path}\n"));

            if spec.initrd.is_some() {
                let initrd_path = format!("boot():/kernels/{}", r#gen.initrd_name());
                conf.push_str(&format!("    module_path: {initrd_path}\n"));
            }

            conf.push_str(&format!("    cmdline: {cmdline}\n\n"));
        }
    }

    neet_core::atomic::atomic_write(conf_path, conf.as_bytes(), 0o644)?;
    println!("limine-install: /boot/limine.conf updated successfully");
    Ok(())
}

/// neet_core::uefi を使って安全に NVRAM を登録
fn register_nvram_if_needed(boot_dir: &Path) -> io::Result<()> {
    if !uefi::is_efivarfs_mounted() {
        println!("limine-install: efivars not mounted, skipping NVRAM registration");
        return Ok(());
    }

    if uefi::has_boot_entry(LIMINE_NVRAM_LABEL) {
        println!("limine-install: NVRAM entry '{LIMINE_NVRAM_LABEL}' already exists, skipping");
        return Ok(());
    }

    let esp = uefi::detect_esp(boot_dir)?;
    println!(
        "limine-install: creating NVRAM entry on {} (part {})...",
        esp.disk, esp.partition
    );

    uefi::create_boot_entry(
        &esp.disk,
        &esp.partition,
        LIMINE_NVRAM_LABEL,
        r"\EFI\BOOT\BOOTX64.EFI",
        None,
    )?;

    Ok(())
}
