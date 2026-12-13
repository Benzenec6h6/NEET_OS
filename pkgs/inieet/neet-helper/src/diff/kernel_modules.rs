use anyhow::{Context, Result};
use colored::*;
use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

pub fn diff_kernel_modules(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    println!("{}", "[Kernel Modules]".bold());

    let old_mods = load_modules(&old_etc.join("modules.conf"))?;
    let new_mods = load_modules(&new_etc.join("modules.conf"))?;

    let mut has_diff = false;

    // 1. 新規追加（neet-activate によって稼働中に modprobe される）
    for m in new_mods.difference(&old_mods) {
        has_diff = true;
        println!(
            "  {} {} {}",
            "[+]".green().bold(),
            m.bold(),
            "(will be loaded dynamically)".cyan()
        );
    }

    // 2. 削除（カーネルから安全に外すには再起動が必要）
    for m in old_mods.difference(&new_mods) {
        has_diff = true;
        println!(
            "  {} {} {}",
            "[-]".red().bold(),
            m.bold(),
            "(⚠️  reboot required to unload from running kernel)".yellow()
        );
    }

    if !has_diff {
        println!("  (no changes)");
    }

    Ok(has_diff)
}

fn load_modules(path: &Path) -> Result<BTreeSet<String>> {
    if !path.exists() {
        return Ok(BTreeSet::new());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;

    let set = data
        .lines()
        .map(|l| l.trim())
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .map(|l| l.to_string())
        .collect();

    Ok(set)
}
