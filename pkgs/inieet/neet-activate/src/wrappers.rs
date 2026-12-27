use nix::unistd::{Gid, Uid, chown};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::fs;
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WrapperConfig {
    pub program: String,
    pub source: PathBuf,
    #[serde(default)]
    pub setuid: bool,
    #[serde(default)]
    pub setgid: bool,
    #[serde(default = "default_root")]
    pub owner: String,
    #[serde(default = "default_root")]
    pub group: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

fn default_root() -> String {
    "root".to_string()
}

pub fn setup_wrappers() -> io::Result<()> {
    let json_path = Path::new("/etc/wrappers.json");
    let wrappers_dir = Path::new("/run/wrappers/bin");

    if !json_path.exists() {
        println!("[wrappers] /etc/wrappers.json not found. Skipping.");
        return Ok(());
    }

    if !wrappers_dir.exists() {
        return Err(io::Error::new(
            io::ErrorKind::NotFound,
            format!(
                "[wrappers] Directory {:?} does not exist. Ensure fs_setup runs before wrappers.",
                wrappers_dir
            ),
        ));
    }

    let file = fs::File::open(json_path)?;
    let configs: Vec<WrapperConfig> =
        serde_json::from_reader(file).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    println!("[wrappers] Setting up {} wrapper(s)...", configs.len());

    let mut expected = HashSet::new();
    for config in &configs {
        expected.insert(config.program.clone());
        let target_path = wrappers_dir.join(&config.program);
        let tmp_path = wrappers_dir.join(format!(".{}.tmp", config.program));

        // 1. コピー
        fs::copy(&config.source, &tmp_path)?;

        // 2. まず所有者を root に変更する (重要！)
        let uid = Uid::from_raw(0);
        let gid = Gid::from_raw(0);
        chown(&tmp_path, Some(uid), Some(gid))
            .map_err(|e| io::Error::new(io::ErrorKind::Other, e))?;

        // 3. その後で権限(Setuidビット)を設定する
        let mut mode = 0o755;
        if config.setuid {
            mode |= 0o4000;
        }
        if config.setgid {
            mode |= 0o2000;
        }
        fs::set_permissions(&tmp_path, fs::Permissions::from_mode(mode))?;

        // 4. Capabilities が指定されていれば setcap を実行
        if !config.capabilities.is_empty() {
            let caps_arg = config.capabilities.join(",");
            const SETCAP_BIN: &str = env!("SETCAP_PATH");

            let status = Command::new(SETCAP_BIN)
                .arg(&caps_arg)
                .arg(&tmp_path)
                .status();

            match status {
                Ok(s) if s.success() => {}
                Ok(s) => eprintln!("[wrappers] warning: setcap failed with status: {s}"),
                Err(e) => {
                    eprintln!("[wrappers] warning: failed to execute setcap ({SETCAP_BIN}): {e}")
                }
            }
        }

        // 5. アトミックに入れ替え
        fs::rename(&tmp_path, target_path)?;
    }

    // /etc/wrappers.json から消えた古いラッパーを削除
    for entry in fs::read_dir(wrappers_dir)?.flatten() {
        let name = entry.file_name();
        let name_str = name.to_string_lossy();
        if !expected.contains(name_str.as_ref()) {
            let path = entry.path();
            if let Err(e) = fs::remove_file(&path) {
                eprintln!(
                    "[wrappers] warning: failed to remove stale wrapper '{}': {e}",
                    path.display()
                );
            }
        }
    }

    Ok(())
}
