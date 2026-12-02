use anyhow::Result;
use colored::*;
use serde::Deserialize;
use std::collections::HashSet;
use std::fs;
use std::path::Path;

#[derive(Debug, Deserialize, PartialEq, Eq, Hash)]
pub struct StateItem {
    pub path: String,
    pub mode: String,
    pub user: String,
    pub group: String,
}

pub fn diff_state_directories(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    println!("{}", "[Impermanence & State]".bold());

    // ディレクトリとファイルの両方を読み込む
    let old_dirs: HashSet<StateItem> = read_json_or_empty(&old_etc.join("state-directories.json"));
    let new_dirs: HashSet<StateItem> = read_json_or_empty(&new_etc.join("state-directories.json"));
    let old_files: HashSet<StateItem> = read_json_or_empty(&old_etc.join("state-files.json"));
    let new_files: HashSet<StateItem> = read_json_or_empty(&new_etc.join("state-files.json"));

    let mut has_diff = false;

    // --- ディレクトリの差分 ---
    for dir in new_dirs.difference(&old_dirs) {
        has_diff = true;
        println!(
            "  {} [dir] {} (mode: {}, {}:{})",
            "[+]".green().bold(),
            dir.path,
            dir.mode,
            dir.user,
            dir.group
        );
    }
    for dir in old_dirs.difference(&new_dirs) {
        has_diff = true;
        if dir.path.starts_with("/persist") {
            println!(
                "  {} [dir] {} unpersisted! Will be WIPED on next boot!",
                "[!] WARNING:".red().bold(),
                dir.path.yellow().bold()
            );
        } else {
            println!("  {} [dir] {}", "[-]".red().bold(), dir.path);
        }
    }

    // --- ★ ファイルの差分 ---
    for file in new_files.difference(&old_files) {
        has_diff = true;
        println!(
            "  {} [file] {} (mode: {}, {}:{})",
            "[+]".green().bold(),
            file.path,
            file.mode,
            file.user,
            file.group
        );
    }
    for file in old_files.difference(&new_files) {
        has_diff = true;
        if file.path.starts_with("/persist") {
            println!(
                "  {} [file] {} unpersisted! Will be WIPED on next boot!",
                "[!] WARNING:".red().bold(),
                file.path.yellow().bold()
            );
        } else {
            println!("  {} [file] {}", "[-]".red().bold(), file.path);
        }
    }

    if !has_diff {
        println!("  (no changes)");
    }
    Ok(has_diff)
}

fn read_json_or_empty<T: for<'de> Deserialize<'de> + Default>(path: &Path) -> T {
    fs::read_to_string(path)
        .ok()
        .and_then(|data| serde_json::from_str(&data).ok())
        .unwrap_or_default()
}
