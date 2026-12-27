use crate::user_group::{resolve_gid, resolve_uid};
use neet_core::atomic;
use nix::errno::Errno;
use nix::fcntl::{OFlag, openat};
use nix::sys::stat::{Mode, mkdirat};
use serde::Deserialize;
use std::collections::HashMap;
use std::ffi::OsStr;
use std::fs::{self, File};
use std::io;
use std::os::fd::OwnedFd;
use std::os::unix::fs::{PermissionsExt, fchown};
use std::path::{Component, Path};

#[derive(Debug, Deserialize)]
pub struct StateDirectory {
    pub path: String,
    pub mode: String,
    pub user: String,
    pub group: String,
}

#[derive(Debug, Deserialize)]
pub struct StateFile {
    pub path: String,
    pub mode: String,
    pub user: String,
    pub group: String,
}

#[derive(Debug, Deserialize)]
pub struct CgroupPlanEntry {
    pub path: String,
    #[serde(default = "default_root")]
    pub user: String,
    #[serde(default = "default_root")]
    pub group: String,
    pub subtree_control: Option<String>,
    #[serde(default)]
    pub settings: HashMap<String, String>,
}

/// /etc/state-files.json をロードして、親ディレクトリ作成、空ファイル作成、権限設定を一括実行
pub fn setup_state_files() -> io::Result<()> {
    let json_path = Path::new("/etc/state-files.json");
    if !json_path.exists() {
        return Ok(());
    }

    let content = fs::read_to_string(json_path)?;
    let files: Vec<StateFile> = serde_json::from_str(&content)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    for file in files {
        let path = Path::new(&file.path);
        let (Some(parent), Some(file_name)) = (path.parent(), path.file_name()) else {
            eprintln!(
                "neet-activate: warning: invalid state file path '{}'",
                path.display()
            );
            continue;
        };
        let uid = resolve_uid(&file.user);
        let gid = resolve_gid(&file.group);
        let mode = u32::from_str_radix(&file.mode, 8).unwrap_or(0o644);

        // 1. "/" から symlink を辿らずに親ディレクトリを作成・オープン
        let parent_dir = match ensure_dir_nofollow(parent, uid, gid, true) {
            Ok(d) => d,
            Err(e) => {
                eprintln!(
                    "neet-activate: warning: skipping state file parent '{}': {e}",
                    parent.display()
                );
                continue;
            }
        };

        // 2. 新規なら 0o600 で作成、既存なら symlink/非通常ファイルを拒否してオープン
        let target = match open_or_create_file_nofollow(&parent_dir, file_name) {
            Ok(f) => f,
            Err(e) => {
                eprintln!(
                    "neet-activate: warning: skipping state file '{}': {e}",
                    path.display()
                );
                continue;
            }
        };

        // 3. 開いた fd に対して chown → chmod の順で適用
        if let Err(e) = apply_owner_and_mode(&target, uid, gid, mode) {
            eprintln!(
                "neet-activate: warning: failed to set perms on '{}': {e}",
                path.display()
            );
        }
    }
    Ok(())
}

/// mount-plan.json をロードしてファイルシステムをマウントする
/// マウントの解釈と実行ロジックはすべて neet-mount に委譲
pub fn setup_filesystems(plan_path: &Path) -> io::Result<()> {
    if !plan_path.exists() {
        eprintln!(
            "neet-activate: warning: mount plan not found at {}",
            plan_path.display()
        );
        return Ok(());
    }

    let entries = neet_mount::load_plan(plan_path)?;
    neet_mount::apply_plan(&entries, Path::new("/"), false)?;

    // --- cgroup v2 のコントローラー有効化 ---
    setup_cgroups()?;
    setup_cgroup_plan()?;

    Ok(())
}

fn default_root() -> String {
    "root".to_string()
}

/// /etc/cgroup-plan.json をロードして cgroup v2 階層を事前構築する
pub fn setup_cgroup_plan() -> io::Result<()> {
    let json_path = Path::new("/etc/cgroup-plan.json");
    if !json_path.exists() {
        return Ok(());
    }

    let content = fs::read_to_string(json_path)?;
    let entries: Vec<CgroupPlanEntry> = serde_json::from_str(&content)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    for entry in entries {
        let path = Path::new(&entry.path);

        // 1. cgroup ディレクトリの作成
        if !path.exists() {
            fs::create_dir_all(path)?;
        }

        // 2. 所有者の設定 (chown)
        let uid = resolve_uid(&entry.user);
        let gid = resolve_gid(&entry.group);
        if uid.is_some() || gid.is_some() {
            let _ = std::os::unix::fs::chown(path, uid, gid);
            let procs = path.join("cgroup.procs");
            if procs.exists() {
                let _ = std::os::unix::fs::chown(&procs, uid, gid);
            }
        }

        // 3. コントローラーの委譲 (subtree_control)
        if let Some(controllers) = entry.subtree_control {
            let subtree_path = path.join("cgroup.subtree_control");
            if let Err(e) = fs::write(&subtree_path, &controllers) {
                // EBUSY などの場合は警告を出して再起動を促す
                eprintln!(
                    "neet-activate: warning: failed to write '{}' to {}: {} (reboot or service restart may be required)",
                    controllers,
                    subtree_path.display(),
                    e
                );
            }
        }

        // 4. 個別パラメータ (pids.max など)
        for (key, value) in entry.settings {
            let setting_path = path.join(&key);
            if let Err(e) = fs::write(&setting_path, &value) {
                eprintln!(
                    "neet-activate: warning: failed to write '{}' to {}: {} (reboot may be required)",
                    value,
                    setting_path.display(),
                    e
                );
            }
        }
    }

    println!("neet-activate: cgroup v2 plan applied successfully");
    Ok(())
}

/// cgroup v2 のルートコントローラーを子サブツリーに委譲する
fn setup_cgroups() -> io::Result<()> {
    let controllers_path = Path::new("/sys/fs/cgroup/cgroup.controllers");
    let subtree_path = Path::new("/sys/fs/cgroup/cgroup.subtree_control");

    if controllers_path.exists() && subtree_path.exists() {
        if let Ok(controllers) = fs::read_to_string(controllers_path) {
            // 利用可能な全コントローラー（例: "cpu memory pids"）の先頭に "+" を付けて書き込む
            let enable_str = controllers
                .split_whitespace()
                .map(|c| format!("+{c}"))
                .collect::<Vec<_>>()
                .join(" ");

            if !enable_str.is_empty() {
                let _ = fs::write(subtree_path, enable_str);
                println!("neet-activate: cgroup v2 controllers enabled in subtree_control");
            }
        }
    }
    Ok(())
}

/// /etc/state-directories.json をロードして、ディレクトリ作成と権限設定を一括実行
pub fn setup_state_directories() -> io::Result<()> {
    let json_path = Path::new("/etc/state-directories.json");
    if !json_path.exists() {
        return Ok(());
    }

    let content = fs::read_to_string(json_path)?;
    let dirs: Vec<StateDirectory> = serde_json::from_str(&content)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    for dir in dirs {
        let path = Path::new(&dir.path);
        let uid = resolve_uid(&dir.user);
        let gid = resolve_gid(&dir.group);
        let mode = u32::from_str_radix(&dir.mode, 8).unwrap_or(0o755);

        // 新規に作った中間ディレクトリは所有者だけ揃える（モードは触らない）
        let dir_file = match ensure_dir_nofollow(path, uid, gid, false) {
            Ok(d) => d,
            Err(e) => {
                eprintln!(
                    "neet-activate: warning: skipping state dir '{}': {e}",
                    path.display()
                );
                continue;
            }
        };

        if let Err(e) = apply_owner_and_mode(&dir_file, uid, gid, mode) {
            eprintln!(
                "neet-activate: warning: failed to set perms on '{}': {e}",
                path.display()
            );
        }
    }
    Ok(())
}

/// "/" から symlink を辿らずにディレクトリを作成・オープンする。
/// chown_created_leaf が true の場合、新規作成した末端ディレクトリにも chown する。
fn ensure_dir_nofollow(
    path: &Path,
    uid: Option<u32>,
    gid: Option<u32>,
    chown_created_leaf: bool,
) -> io::Result<File> {
    if !path.is_absolute() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("path must be absolute: '{}'", path.display()),
        ));
    }

    let mut components: Vec<&OsStr> = Vec::new();
    for comp in path.components() {
        match comp {
            Component::RootDir | Component::CurDir => {}
            Component::ParentDir => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    format!("'..' is not allowed in '{}'", path.display()),
                ));
            }
            Component::Normal(name) => components.push(name),
            Component::Prefix(_) => {}
        }
    }

    let mut dir_fd: OwnedFd = File::open("/")?.into();
    let dir_flags = OFlag::O_RDONLY | OFlag::O_DIRECTORY | OFlag::O_NOFOLLOW | OFlag::O_CLOEXEC;
    let last_idx = components.len().saturating_sub(1);

    for (i, name) in components.into_iter().enumerate() {
        match openat(&dir_fd, name, dir_flags, Mode::empty()) {
            Ok(next) => dir_fd = next,
            Err(Errno::ENOENT) => {
                let mut created = false;
                match mkdirat(&dir_fd, name, Mode::from_bits_truncate(0o755)) {
                    Ok(()) => created = true,
                    Err(Errno::EEXIST) => {}
                    Err(e) => return Err(io::Error::from(e)),
                }
                let next =
                    openat(&dir_fd, name, dir_flags, Mode::empty()).map_err(io::Error::from)?;
                if created
                    && (chown_created_leaf || i < last_idx)
                    && (uid.is_some() || gid.is_some())
                {
                    fchown(&next, uid, gid)?;
                }
                dir_fd = next;
            }
            Err(e) => return Err(io::Error::from(e)),
        }
    }

    Ok(File::from(dir_fd))
}

/// 親ディレクトリ fd に対して、新規なら 0o600 で作成し、既存なら symlink / 非通常ファイルを拒否して開く。
fn open_or_create_file_nofollow(dir: &File, file_name: &OsStr) -> io::Result<File> {
    let create_flags =
        OFlag::O_WRONLY | OFlag::O_CREAT | OFlag::O_EXCL | OFlag::O_NOFOLLOW | OFlag::O_CLOEXEC;
    match openat(
        dir,
        file_name,
        create_flags,
        Mode::from_bits_truncate(0o600),
    ) {
        Ok(fd) => Ok(File::from(fd)),
        Err(Errno::EEXIST) => {
            let existing_flags =
                OFlag::O_RDONLY | OFlag::O_NOFOLLOW | OFlag::O_NONBLOCK | OFlag::O_CLOEXEC;
            let fd =
                openat(dir, file_name, existing_flags, Mode::empty()).map_err(io::Error::from)?;
            let file = File::from(fd);
            if !file.metadata()?.is_file() {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "target is not a regular file",
                ));
            }
            Ok(file)
        }
        Err(e) => Err(io::Error::from(e)),
    }
}

fn apply_owner_and_mode(
    file: &File,
    uid: Option<u32>,
    gid: Option<u32>,
    mode: u32,
) -> io::Result<()> {
    if uid.is_some() || gid.is_some() {
        fchown(file, uid, gid)?;
    }
    file.set_permissions(fs::Permissions::from_mode(mode & 0o7777))
}

/// 基本的な互換シンボリックリンクや空ログファイルを整える
pub fn setup_base_directories() -> io::Result<()> {
    // 伝統的なアカウンティング / ログ用空ファイルの担保
    let var_log_files: &[(&str, u32)] = &[
        ("/var/log/lastlog", 0o664),
        ("/var/log/wtmp", 0o664),
        ("/var/log/btmp", 0o600),
    ];

    for (file, mode) in var_log_files {
        let path = Path::new(file);
        let (Some(parent), Some(file_name)) = (path.parent(), path.file_name()) else {
            continue;
        };
        let parent_dir = match ensure_dir_nofollow(parent, None, None, false) {
            Ok(d) => d,
            Err(e) => {
                eprintln!(
                    "neet-activate: warning: skipping base dir '{}': {e}",
                    parent.display()
                );
                continue;
            }
        };
        match open_or_create_file_nofollow(&parent_dir, file_name) {
            Ok(f) => {
                if let Err(e) = apply_owner_and_mode(&f, None, None, *mode) {
                    eprintln!(
                        "neet-activate: warning: failed to set perms on '{}': {e}",
                        path.display()
                    );
                }
            }
            Err(e) => {
                eprintln!(
                    "neet-activate: warning: skipping base file '{}': {e}",
                    path.display()
                );
            }
        }
    }

    // 互換シンボリックリンクの作成
    atomic::atomic_symlink(Path::new("/run"), Path::new("/var/run"))?;
    atomic::atomic_symlink(Path::new("/run/lock"), Path::new("/var/lock"))?;
    atomic::atomic_symlink(Path::new("/bin"), Path::new("/sbin"))?;

    // D-Bus 用の machine-id 互換シンボリックリンク
    fs::create_dir_all("/var/lib/dbus")?;
    atomic::atomic_symlink(
        Path::new("/etc/machine-id"),
        Path::new("/var/lib/dbus/machine-id"),
    )?;

    // グラフィックスドライバのリンク
    let gfx = Path::new("/run/current-system/graphics-drivers");
    if gfx.exists() {
        atomic::atomic_symlink(gfx, Path::new("/run/opengl-driver"))?;
    }
    let gfx32 = Path::new("/run/current-system/graphics-drivers-32bit");
    if gfx32.exists() {
        atomic::atomic_symlink(gfx32, Path::new("/run/opengl-driver-32"))?;
    }

    Ok(())
}
