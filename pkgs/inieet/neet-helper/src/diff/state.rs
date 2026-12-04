use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

#[derive(Debug, Deserialize, PartialEq, Eq, Clone)]
pub struct StateItem {
    pub path: String,
    pub mode: String,
    pub user: String,
    pub group: String,
}

pub fn diff_state_directories(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    println!("{}", "[Impermanence & State]".bold());

    let old_dirs = load_state_map(&old_etc.join("state-directories.json"))?;
    let new_dirs = load_state_map(&new_etc.join("state-directories.json"))?;
    let old_files = load_state_map(&old_etc.join("state-files.json"))?;
    let new_files = load_state_map(&new_etc.join("state-files.json"))?;

    let mut has_diff = false;

    has_diff |= diff_items("dir", &old_dirs, &new_dirs);
    has_diff |= diff_items("file", &old_files, &new_files);

    if !has_diff {
        println!("  (no changes)");
    }
    Ok(has_diff)
}

fn diff_items(
    kind: &str,
    old: &BTreeMap<String, StateItem>,
    new: &BTreeMap<String, StateItem>,
) -> bool {
    let mut changed = false;

    // 1. 追加 & 属性変更
    for (path, n) in new {
        match old.get(path) {
            None => {
                changed = true;
                println!(
                    "  {} [{}] {} (mode: {}, {}:{})",
                    "[+]".green().bold(),
                    kind,
                    path,
                    n.mode,
                    n.user,
                    n.group
                );
            }
            Some(o) if o != n => {
                changed = true;
                println!(
                    "  {} [{}] {} ({}:{} {} -> {}:{} {})",
                    "[~]".yellow().bold(),
                    kind,
                    path,
                    o.user,
                    o.group,
                    o.mode,
                    n.user,
                    n.group,
                    n.mode
                );
            }
            _ => {}
        }
    }

    // 2. 削除（unpersisted 警告）
    for (path, item) in old {
        if !new.contains_key(path) {
            changed = true;
            // 文字列ではなくパスコンポーネントとして /persist 配下か判定
            if Path::new(&item.path).starts_with("/persist") {
                println!(
                    "  {} [{}] {} unpersisted! Will be WIPED on next boot!",
                    "[!] WARNING:".red().bold(),
                    kind,
                    item.path.yellow().bold()
                );
            } else {
                println!("  {} [{}] {}", "[-]".red().bold(), kind, item.path);
            }
        }
    }

    changed
}

fn load_state_map(path: &Path) -> Result<BTreeMap<String, StateItem>> {
    if !path.exists() {
        return Ok(BTreeMap::new());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;

    // JSONの形式が 配列 `[ {path: ...}, ... ]` の場合
    let list: Vec<StateItem> = serde_json::from_str(&data)
        .with_context(|| format!("failed to parse {}", path.display()))?;

    Ok(list
        .into_iter()
        .map(|item| (item.path.clone(), item))
        .collect())
}
