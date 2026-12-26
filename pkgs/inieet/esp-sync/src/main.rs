use neet_core::{atomic, generation};
use std::collections::HashSet;
use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

struct Opts {
    boot_dir: PathBuf,
    profiles_dir: PathBuf,
    key: Option<PathBuf>,
    cert: Option<PathBuf>,
    tpm_key: Option<PathBuf>,
    tpm_pub: Option<PathBuf>,
    max_generations: Option<usize>,
    gc_only: bool,
}

fn parse_args() -> Result<Opts, String> {
    let mut args = env::args().skip(1);
    let mut boot_dir = None;
    let mut profiles_dir = PathBuf::from(generation::PROFILES);
    let mut key = None;
    let mut cert = None;
    let mut tpm_key = None;
    let mut tpm_pub = None;
    let mut max_generations = None;
    let mut gc_only = false;

    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--profiles" => {
                profiles_dir = PathBuf::from(
                    args.next()
                        .ok_or("esp-sync: missing value for --profiles")?,
                );
            }
            "--key" => {
                key = Some(PathBuf::from(
                    args.next().ok_or("esp-sync: missing value for --key")?,
                ));
            }
            "--cert" => {
                cert = Some(PathBuf::from(
                    args.next().ok_or("esp-sync: missing value for --cert")?,
                ));
            }
            "--tpm-key" => {
                tpm_key = Some(PathBuf::from(
                    args.next().ok_or("esp-sync: missing value for --tpm-key")?,
                ));
            }
            "--tpm-pub" => {
                tpm_pub = Some(PathBuf::from(
                    args.next().ok_or("esp-sync: missing value for --tpm-pub")?,
                ));
            }
            "--max-generations" => {
                let val = args
                    .next()
                    .ok_or("esp-sync: missing value for --max-generations")?;
                let n = val
                    .parse::<usize>()
                    .map_err(|e| format!("esp-sync: invalid --max-generations '{val}': {e}"))?;
                if n == 0 {
                    return Err("esp-sync: --max-generations must be >= 1".to_string());
                }
                max_generations = Some(n);
            }
            "--gc-only" => {
                gc_only = true;
            }
            "--help" | "-h" => {
                return Err("help".to_string());
            }
            s if !s.starts_with('-') && boot_dir.is_none() => {
                boot_dir = Some(PathBuf::from(s));
            }
            _ => return Err(format!("esp-sync: unexpected argument or option '{arg}'")),
        }
    }

    let boot_dir = boot_dir.ok_or(
        "usage: esp-sync [--profiles <dir>] [--key <db.key>] [--cert <db.crt>] [--tpm-key <key>] [--tpm-pub <pem>] [--max-generations <N>] [--gc-only] <boot-dir>",
    )?;

    Ok(Opts {
        boot_dir,
        profiles_dir,
        key,
        cert,
        tpm_key,
        tpm_pub,
        max_generations,
        gc_only,
    })
}

/// coreutils `df -B1 -P` で利用可能バイト数を取得（失敗時は None を返しフォールバック）
fn available_bytes(path: &Path) -> Option<u64> {
    let out = Command::new("df")
        .args(["-B1", "-P"])
        .arg(path)
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let stdout = String::from_utf8_lossy(&out.stdout);
    let line = stdout.lines().nth(1)?;
    line.split_whitespace().nth(3)?.parse::<u64>().ok()
}

/// 新規に作成が必要なファイルの概算サイズを計算する（既存キャッシュは無視）
fn estimate_missing_payload_bytes(
    generations: &[generation::Generation],
    efi_linux_dir: &Path,
    kernels_dir: &Path,
) -> io::Result<u64> {
    let mut total = 0u64;
    for r#gen in generations {
        let Some(spec) = r#gen.bootspec()? else {
            continue;
        };
        if let Some(ref uki_src) = spec.uki {
            let dest = efi_linux_dir.join(r#gen.uki_name());
            if !dest.exists() {
                total = total.saturating_add(fs::metadata(uki_src)?.len());
                total = total.saturating_add(64 * 1024); // 署名 + .hash 用マージン
            }
        } else {
            let dest_kernel = kernels_dir.join(r#gen.kernel_name());
            if !dest_kernel.exists() {
                total = total.saturating_add(fs::metadata(&spec.kernel)?.len());
            }
            if let Some(ref initrd_src) = spec.initrd {
                let dest_initrd = kernels_dir.join(r#gen.initrd_name());
                if !dest_initrd.exists() {
                    total = total.saturating_add(fs::metadata(initrd_src)?.len());
                }
            }
        }
    }
    Ok(total)
}

#[derive(serde::Deserialize)]
struct UkiManifest {
    linux: PathBuf,
    initrd: PathBuf,
    cmdline: PathBuf,
    osrel: PathBuf,
    sbat: PathBuf,
}

fn sign_pcr11_if_needed(
    uki_manifest_path: &Path,
    dest_sig: &Path,
    tpm_key: Option<&Path>,
    tpm_pub: Option<&Path>,
) -> io::Result<()> {
    let (Some(key), Some(pubkey)) = (tpm_key, tpm_pub) else {
        return Ok(());
    };
    if !key.exists() || !pubkey.exists() || dest_sig.exists() {
        return Ok(());
    }

    let raw = fs::read_to_string(uki_manifest_path)?;
    let manifest: UkiManifest = serde_json::from_str(&raw).map_err(|e| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("invalid uki manifest: {e}"),
        )
    })?;

    println!(
        "esp-sync: signing PCR 11 measurement for UKI -> {}",
        dest_sig.display()
    );

    let mut cmd = Command::new("systemd-measure");
    cmd.arg("sign")
        .arg("--phase=:") // ★ s6-rc では systemd-pcrphase が走らないため必須
        .arg(format!("--linux={}", manifest.linux.display()))
        .arg(format!("--initrd={}", manifest.initrd.display()))
        .arg(format!("--cmdline={}", manifest.cmdline.display()))
        .arg(format!("--osrel={}", manifest.osrel.display()));

    if fs::metadata(&manifest.sbat)
        .map(|m| m.len() > 0)
        .unwrap_or(false)
    {
        cmd.arg(format!("--sbat={}", manifest.sbat.display()));
    }

    let output = cmd
        .arg("--bank=sha256")
        .arg(format!("--private-key={}", key.display()))
        .arg(format!("--public-key={}", pubkey.display()))
        .output()
        .map_err(|e| {
            io::Error::new(
                io::ErrorKind::Other,
                format!("failed to execute systemd-measure: {e}"),
            )
        })?;

    if !output.status.success() {
        let err_msg = String::from_utf8_lossy(&output.stderr);
        return Err(io::Error::new(
            io::ErrorKind::Other,
            format!("systemd-measure sign failed: {err_msg}"),
        ));
    }

    atomic::atomic_write(dest_sig, &output.stdout, 0o644)?;
    Ok(())
}

fn main() -> io::Result<()> {
    let opts = match parse_args() {
        Ok(o) => o,
        Err(msg) => {
            eprintln!("{msg}");
            std::process::exit(1);
        }
    };

    if !opts.boot_dir.exists() {
        return Err(io::Error::new(
            io::ErrorKind::NotFound,
            format!("boot directory does not exist: {}", opts.boot_dir.display()),
        ));
    }

    println!("esp-sync: target ESP at {}", opts.boot_dir.display());

    let efi_linux_dir = opts.boot_dir.join("EFI/Linux");
    let kernels_dir = opts.boot_dir.join("kernels");
    fs::create_dir_all(&efi_linux_dir)?;
    fs::create_dir_all(&kernels_dir)?;

    let (generations, skipped) =
        generation::list_limited(&opts.profiles_dir, opts.max_generations)?;
    for (num, err) in skipped {
        eprintln!("esp-sync: warning: skipped generation {num}: {err}");
    }

    if generations.is_empty() {
        eprintln!("esp-sync: [WARNING] no generations found, skipping sync");
        return Ok(());
    }

    // 古い世代のクリーンアップ (GC)
    let active_gens: HashSet<u32> = generations.iter().map(|g| g.number).collect();
    for removed in neet_core::cleanup::cleanup_stale_generation_files(&efi_linux_dir, &active_gens)?
    {
        println!("esp-sync: removed obsolete file {}", removed.display());
    }
    for removed in neet_core::cleanup::cleanup_stale_generation_files(&kernels_dir, &active_gens)? {
        println!("esp-sync: removed obsolete file {}", removed.display());
    }

    if opts.gc_only {
        return Ok(());
    }

    // TPM PolicyAuthorize 検証用の公開鍵を ESP に配置（Stage 1 からも参照するため）
    if let Some(pubkey) = opts.tpm_pub.as_deref() {
        if pubkey.exists() {
            let dest_pub = efi_linux_dir.join("tpm-pcr.pub.pem");
            if atomic::atomic_copy_if_changed(pubkey, &dest_pub, 0o644)? {
                println!("esp-sync: installed {}", dest_pub.display());
            }
        }
    }

    let needed = estimate_missing_payload_bytes(&generations, &efi_linux_dir, &kernels_dir)?;
    if needed > 0 {
        if let Some(avail) = available_bytes(&opts.boot_dir) {
            // 1 MiB の安全マージン
            let required_with_margin = needed.saturating_add(1024 * 1024);
            if avail < required_with_margin {
                return Err(io::Error::new(
                    io::ErrorKind::Other,
                    format!(
                        "insufficient space on ESP ({}): need ~{} MiB, available {} MiB. \
                         Reduce boot.loader.generationLimit or run 'neet-gc'.",
                        opts.boot_dir.display(),
                        required_with_margin / (1024 * 1024),
                        avail / (1024 * 1024),
                    ),
                ));
            }
        }
    }

    // ペイロードの同期と署名
    let (resolved_key, resolved_cert) = neet_core::secureboot::resolve_signing_pair(
        opts.key.as_deref(),
        opts.cert.as_deref(),
        Some("esp-sync"),
    )
    .unzip();

    for r#gen in &generations {
        let Some(spec) = r#gen.bootspec()? else {
            continue;
        };

        if let Some(ref uki_src) = spec.uki {
            let uki_filename = r#gen.uki_name();
            let dest_uki = efi_linux_dir.join(&uki_filename);
            let dest_pcr_sig = efi_linux_dir.join(format!("{}.pcr.json", uki_filename));

            // 1. UKI の配置とセキュアブート署名
            neet_core::secureboot::install_and_sign_efi_cached(
                Path::new(uki_src),
                &dest_uki,
                resolved_key,
                resolved_cert,
                Some("esp-sync"),
            )?;

            // 2. UKI の PCR 11 予測と署名
            if let Some(ref uki_manifest) = spec.uki_manifest {
                sign_pcr11_if_needed(
                    Path::new(uki_manifest),
                    &dest_pcr_sig,
                    opts.tpm_key.as_deref(),
                    opts.tpm_pub.as_deref(),
                )?;
            }
        } else {
            // (非 UKI 用の既存フォールバックコード)
            let vmlinuz_filename = r#gen.kernel_name();
            let dest_kernel = kernels_dir.join(&vmlinuz_filename);
            if atomic::atomic_copy_if_changed(Path::new(&spec.kernel), &dest_kernel, 0o755)? {
                println!("esp-sync: installed {}", dest_kernel.display());
            }

            if let Some(ref initrd_src) = spec.initrd {
                let initrd_filename = r#gen.initrd_name();
                let dest_initrd = kernels_dir.join(&initrd_filename);
                if atomic::atomic_copy_if_changed(Path::new(initrd_src), &dest_initrd, 0o644)? {
                    println!("esp-sync: installed {}", dest_initrd.display());
                }
            }
        }
    }

    println!("esp-sync: payload sync completed successfully");
    Ok(())
}
