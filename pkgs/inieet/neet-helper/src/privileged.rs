use anyhow::{Context, Result, bail};
use clap::Subcommand;
use neet_core::manifest::{self, Core};
use nix::unistd::{Group, Uid, User};
use std::collections::BTreeSet;
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

const STORE: &str = "/nix/store";
const PROFILE: &str = "/nix/var/nix/profiles/system";

#[derive(Subcommand, Debug)]
pub enum PrivOp {
    /// profile 更新 → bootloader → activate (userspace) → s6-rc-update
    Switch {
        toplevel: PathBuf,
        #[arg(long)]
        force: bool,
    },
    /// profile 更新 → bootloader のみ
    Boot { toplevel: PathBuf },
    /// システムプロファイルの削除 → Store GC → bootloader 同期
    Gc {
        /// 例: "+5" (最新5世代維持), "30d", "12 13"
        generations: String,
        #[arg(long)]
        keep_direnv: bool,
    },
}

impl PrivOp {
    fn to_args(&self) -> Vec<OsString> {
        match self {
            PrivOp::Switch { toplevel, force } => {
                let mut v = vec!["switch".into(), toplevel.clone().into_os_string()];
                if *force {
                    v.push("--force".into());
                }
                v
            }
            PrivOp::Boot { toplevel } => {
                vec!["boot".into(), toplevel.clone().into_os_string()]
            }
            PrivOp::Gc {
                generations,
                keep_direnv,
            } => {
                let mut v = vec!["gc".into(), generations.clone().into()];
                if *keep_direnv {
                    v.push("--keep-direnv".into());
                }
                v
            }
        }
    }
}

// ───────────── クライアント側 ─────────────

/// root ならそのまま実行、そうでなければ s6-sudo 経由で `neet priv ...` を呼ぶ
pub fn invoke(op: &PrivOp) -> Result<()> {
    if Uid::current().is_root() {
        return execute(op);
    }

    let sock = std::env::var("NEET_ADMIN_SOCK").unwrap_or_else(|_| "/run/neet-admin/sock".into());
    let s6_sudo = std::env::var("NEET_S6_SUDO").unwrap_or_else(|_| "s6-sudo".into());

    let status = Command::new(&s6_sudo)
        .arg(&sock)
        .args(op.to_args())
        .status()
        .with_context(|| {
            format!(
                "Failed to execute {} (is neet-admin-server running?)",
                s6_sudo
            )
        })?;

    if !status.success() {
        bail!("privileged operation failed: {}", status);
    }
    Ok(())
}

// ───────────── サーバ (root) 側 ─────────────

/// `neet priv ...` のエントリ。s6-sudod から起動される。
pub fn serve(op: PrivOp) -> Result<()> {
    if !Uid::current().is_root() {
        bail!("neet priv must run as root (via neet-admin-server)");
    }
    let uid = authorize()?;
    eprintln!("[neet-priv] authorized uid={} op={:?}", uid, op);
    execute(&op)
}

/// 接続元 uid が root か許可グループのメンバーであることを確認する。
/// ソケットのディレクトリ権限に対する二重チェック。
fn authorize() -> Result<u32> {
    // 【セキュリティ修正】
    // s6-ipcserver / s6-sudod から渡される環境変数が存在しない場合は即座に拒絶 (fail-closed)
    let raw_uid = std::env::var("IPCREMOTEEUID").map_err(|_| {
        anyhow::anyhow!(
            "access denied: missing IPCREMOTEEUID (must be invoked via s6-ipcserver/s6-sudo)"
        )
    })?;

    let uid: u32 = raw_uid
        .parse()
        .with_context(|| format!("invalid IPCREMOTEEUID format: {}", raw_uid))?;

    if uid == 0 {
        return Ok(uid);
    }

    let group_name = std::env::var("NEET_ALLOWED_GROUP").unwrap_or_else(|_| "wheel".into());
    let user =
        User::from_uid(Uid::from_raw(uid))?.with_context(|| format!("unknown uid {}", uid))?;
    let group = Group::from_name(&group_name)?
        .with_context(|| format!("group '{}' not found", group_name))?;

    if user.gid == group.gid || group.mem.iter().any(|m| m == &user.name) {
        Ok(uid)
    } else {
        bail!(
            "permission denied: uid {} is not in group '{}'",
            uid,
            group_name
        );
    }
}

/// toplevel は /nix/store 直下のパスでなければならない（symlink も解決して確認）
fn validate_toplevel(p: &Path) -> Result<PathBuf> {
    let real = fs::canonicalize(p).with_context(|| format!("cannot resolve {}", p.display()))?;
    if real.parent() != Some(Path::new(STORE)) {
        bail!(
            "toplevel must be a direct child of {}: {}",
            STORE,
            real.display()
        );
    }
    Ok(real)
}

fn run(mut cmd: Command) -> Result<()> {
    let name = cmd.get_program().to_string_lossy().into_owned();
    let status = cmd
        .status()
        .with_context(|| format!("Failed to execute {}", name))?;
    if !status.success() {
        bail!("'{}' failed with exit status: {}", name, status);
    }
    Ok(())
}

fn set_profile(toplevel: &Path) -> Result<()> {
    println!("==> [neet] Updating system profile...");
    let mut c = Command::new("nix-env");
    c.args(["-p", PROFILE, "--set"]).arg(toplevel);
    run(c)
}

fn install_bootloader(toplevel: &Path) -> Result<()> {
    let bootloader = toplevel.join("bin/install-bootloader");
    if bootloader.exists() {
        println!("==> [neet] Updating bootloader...");
        run(Command::new(&bootloader)).context("bootloader update failed")?;
    }
    Ok(())
}

/// これが変わったら、実行中カーネルの modprobe / firmware ロードを壊さないよう
/// modules・firmware のリンクを booted のまま据え置く
const KERNEL_BOUND_KEYS: &[&str] = &["kernel", "modules", "firmware"];

/// 変換ファイルを書く。対象が空なら None
fn write_conv_file(restart: &BTreeSet<String>) -> Result<Option<PathBuf>> {
    if restart.is_empty() {
        return Ok(None);
    }
    let body = neet_core::s6::conv_body(restart)?;
    fs::create_dir_all("/run/neet")?;
    let path = PathBuf::from(format!("/run/neet/s6-conv.{}", std::process::id()));
    fs::write(&path, body)?;
    Ok(Some(path))
}

#[derive(Debug, serde::Deserialize)]
struct SecretsRuntime {
    binary: String,
    backend: String,
    identity_path: String,
    tpm_pub_key: String,
    out_dir: String,
}

impl SecretsRuntime {
    fn same_config(&self, other: &Self) -> bool {
        self.backend == other.backend
            && self.identity_path == other.identity_path
            && self.tpm_pub_key == other.tpm_pub_key
            && self.out_dir == other.out_dir
    }
}

fn read_secrets_runtime(etc: &Path) -> Result<Option<SecretsRuntime>> {
    let path = etc.join("secrets-runtime.json");
    if !path.exists() {
        return Ok(None);
    }
    let data =
        fs::read_to_string(&path).with_context(|| format!("failed to read {}", path.display()))?;
    let rt = serde_json::from_str(&data)
        .with_context(|| format!("failed to parse {}", path.display()))?;
    Ok(Some(rt))
}

fn sync_secrets_on_switch(
    current: Option<&Core>,
    new: &Core,
    secret_diff: &crate::diff::secrets::SecretsDiff,
) -> Result<bool> {
    let Some(new_rt) = read_secrets_runtime(&new.etc())? else {
        return Ok(false);
    };
    let manifest_path = new.etc().join("secrets-manifest.json");
    if !manifest_path.exists() {
        return Ok(false);
    }

    let old_rt = current
        .map(|c| read_secrets_runtime(&c.etc()))
        .transpose()?
        .flatten();
    let runtime_changed = old_rt
        .as_ref()
        .map_or(true, |old| !old.same_config(&new_rt));

    if secret_diff.is_empty() && !runtime_changed {
        return Ok(false);
    }

    let mut cmd = Command::new(&new_rt.binary);
    cmd.arg("decrypt")
        .arg("--manifest")
        .arg(&manifest_path)
        .arg("--out-dir")
        .arg(&new_rt.out_dir);

    match new_rt.backend.as_str() {
        "tpm2" => {
            cmd.arg("--tpm")
                .arg("--tpm-pub-key")
                .arg(&new_rt.tpm_pub_key);
        }
        "ssh" => {
            if !Path::new(&new_rt.identity_path).exists() {
                bail!(
                    "SSH host key {} not found; skipping decryption",
                    new_rt.identity_path
                );
            }
            cmd.arg("--key").arg(&new_rt.identity_path);
        }
        other => bail!("unknown secrets backend: {other}"),
    }

    println!("==> [neet] Re-decrypting updated secrets...");
    run(cmd)?;
    Ok(true)
}

fn execute(op: &PrivOp) -> Result<()> {
    match op {
        PrivOp::Boot { toplevel } => {
            let toplevel = validate_toplevel(toplevel)?;
            Core::load(&toplevel).context("not a valid NEET OS toplevel")?;
            set_profile(&toplevel)?;
            install_bootloader(&toplevel)?;
            println!("==> [neet] Boot configuration updated. Will take effect on next reboot.");
            Ok(())
        }

        PrivOp::Switch { toplevel, force } => {
            let toplevel = validate_toplevel(toplevel)?;
            let core = Core::load(&toplevel).context("not a valid NEET OS toplevel")?;

            // 1. 判定(何も変更する前に)
            let changes = crate::diff::boot_changes(&core);
            let reboot_reason = crate::diff::reboot_labels(&changes);
            let kernel_bound = !*force
                && changes
                    .iter()
                    .any(|c| KERNEL_BOUND_KEYS.contains(&c.key.as_str()));
            let current = manifest::current().ok();
            let booted = manifest::booted().ok();
            let secret_diff = current
                .as_ref()
                .map(|c| crate::diff::secrets::compute_diff(&c.etc(), &core.etc()))
                .transpose()?
                .unwrap_or_default();
            let mut s6_plan =
                crate::diff::s6::plan_system(current.as_ref(), booted.as_ref(), &core);

            // 2. プロファイルとブートローダー
            set_profile(&toplevel)?;
            install_bootloader(&toplevel)?;

            // 3. userspace の live switch
            println!("==> [neet] Activating live configuration...");
            let mut c = Command::new("neet-activate");
            c.arg("switch").arg(&core.path);
            if kernel_bound {
                c.arg("--keep-booted-kernel-bound");
            }
            run(c)?;

            // 3.5. secrets の差分復号（失敗しても switch は止めず held へ回す）
            match sync_secrets_on_switch(current.as_ref(), &core, &secret_diff) {
                Ok(true) if !secret_diff.affected_services.is_empty() => {
                    let cur_svcs = current
                        .as_ref()
                        .map(|c| neet_core::s6::read_system_services(&c.etc()).unwrap_or_default())
                        .unwrap_or_default();
                    let new_svcs =
                        neet_core::s6::read_system_services(&core.etc()).unwrap_or_default();
                    let (extra_restart, extra_held) = neet_core::s6::filter_extra_restarts(
                        &cur_svcs,
                        &new_svcs,
                        &secret_diff.affected_services,
                    );
                    s6_plan.restart.extend(extra_restart);
                    for (n, why) in extra_held {
                        s6_plan.held.entry(n).or_insert(why);
                    }
                }
                Ok(_) => {}
                Err(e) => {
                    eprintln!("==> [neet] warning: failed to sync secrets: {e}");
                    for svc in &secret_diff.affected_services {
                        s6_plan
                            .held
                            .entry(svc.clone())
                            .or_insert_with(|| "secret sync failed; reboot required".to_string());
                    }
                    if secret_diff.affected_services.is_empty() && !secret_diff.is_empty() {
                        s6_plan
                            .held
                            .entry("secrets".to_string())
                            .or_insert_with(|| "secret sync failed; reboot required".to_string());
                    }
                }
            }

            // 4. s6-rc-update(neet-activate で /etc が更新された後に走る)
            let live_s6 = Path::new("/run/s6-rc");
            if let Some(s6_db) = core.s6_rc() {
                if live_s6.exists() {
                    println!("==> [neet] Updating system s6-rc service database...");
                    let conv = write_conv_file(&s6_plan.restart)?;
                    let mut c = Command::new("s6-rc-update");
                    c.args(["-l", "/run/s6-rc"]);
                    if let Some(p) = &conv {
                        c.arg("-f").arg(p);
                    }
                    c.arg(&s6_db);
                    let r = run(c);
                    if let Some(p) = conv {
                        let _ = fs::remove_file(p);
                    }
                    r.context("activation succeeded but s6-rc-update failed")?;
                }
            }

            // 5. 完了通知
            match reboot_reason {
                Some(reason) => {
                    println!("--------------------------------------------------");
                    println!("==> [neet] Userspace switched successfully!");
                    println!(" ⚠️  Reboot required to apply: {}", reason);
                    println!("--------------------------------------------------");
                }
                None => {
                    println!("==> [neet] Successfully switched to new configuration!");
                }
            }

            if !s6_plan.held.is_empty() {
                println!(" ⏳ Held services (applied at next reboot):");
                for (n, why) in &s6_plan.held {
                    println!("    * {n} ({why})");
                }
            }

            Ok(())
        }

        PrivOp::Gc {
            generations,
            keep_direnv,
        } => {
            println!("==================================================");
            println!(" [neet] Cleaning up old system generations");
            println!("==================================================");

            // 世代指定の簡易バリデーション (数字, +, d, スペース のみ許可)
            if !generations
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '+' || c == ' ')
            {
                bail!("invalid generations specification: '{}'", generations);
            }

            // 1. 指定世代の削除
            println!(
                "==> [neet] Removing system profile generation(s): {}...",
                generations
            );
            let mut c = Command::new("nix-env");
            c.args(["-p", PROFILE, "--delete-generations", generations]);
            run(c).context("failed to delete system profile generations")?;

            // 2. 壊れた自動 GC ルートのクリーンアップ
            let _ = Command::new("find")
                .args(["/nix/var/nix/gcroots/auto/", "-xtype", "l", "-delete"])
                .status();

            if !*keep_direnv {
                println!("==> [neet] Purging active direnv gcroots...");
                // リンク先が .direnv を含む auto gcroots を明示的に削除
                purge_direnv_gcroots();
            } else {
                println!("==> [neet] Preserving nix-direnv environments (gcroots kept intact).");
            }

            // 3. Nix Store のガベージコレクション
            println!("==> [neet] Collecting garbage from Nix Store...");
            let mut c = Command::new("nix-store");
            c.arg("--gc");
            run(c).context("nix-store --gc failed")?;

            // 4. ブートローダー環境の同期
            println!("==> [neet] Synchronizing bootloader environment...");
            install_bootloader(Path::new(PROFILE))?;

            println!("==================================================");
            println!(" [neet] System cleanup completed successfully!");
            println!("==================================================");
            Ok(())
        }
    }
}

/// リンク先に ".direnv" を含む自動 GC ルートを検索して削除する
fn purge_direnv_gcroots() {
    let auto_roots = Path::new("/nix/var/nix/gcroots/auto");
    if let Ok(entries) = fs::read_dir(auto_roots) {
        for entry in entries.flatten() {
            if let Ok(target) = fs::read_link(entry.path()) {
                if target.to_string_lossy().contains(".direnv") {
                    let _ = fs::remove_file(entry.path());
                }
            }
        }
    }
}
