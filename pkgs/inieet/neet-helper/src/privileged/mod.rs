mod gc;
mod secrets;
mod switch;

use anyhow::{Context, Result, bail};
use clap::Subcommand;
use nix::unistd::{Group, Uid, User};
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

const STORE: &str = "/nix/store";
pub(super) const PROFILE: &str = "/nix/var/nix/profiles/system";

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
        /// 例: "+5" (最新5世代維持), "30d", "12 13", "old"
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

fn execute(op: &PrivOp) -> Result<()> {
    match op {
        PrivOp::Boot { toplevel } => switch::boot(toplevel),
        PrivOp::Switch { toplevel, force } => switch::switch(toplevel, *force),
        PrivOp::Gc {
            generations,
            keep_direnv,
        } => gc::gc(generations, *keep_direnv),
    }
}

// ───────────── 共通ヘルパ ─────────────

/// toplevel は /nix/store 直下のパスでなければならない（symlink も解決して確認）
pub(super) fn validate_toplevel(p: &Path) -> Result<PathBuf> {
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

pub(super) fn run(mut cmd: Command) -> Result<()> {
    let name = cmd.get_program().to_string_lossy().into_owned();
    let status = cmd
        .status()
        .with_context(|| format!("Failed to execute {}", name))?;
    if !status.success() {
        bail!("'{}' failed with exit status: {}", name, status);
    }
    Ok(())
}

pub(super) fn set_profile(toplevel: &Path) -> Result<()> {
    println!("==> [neet] Updating system profile...");
    let mut c = Command::new("nix-env");
    c.args(["-p", PROFILE, "--set"]).arg(toplevel);
    run(c)
}

pub(super) fn install_bootloader(toplevel: &Path) -> Result<()> {
    let bootloader = toplevel.join("bin/install-bootloader");
    if bootloader.exists() {
        println!("==> [neet] Updating bootloader...");
        run(Command::new(&bootloader)).context("bootloader update failed")?;
    }
    Ok(())
}
