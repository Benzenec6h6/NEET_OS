use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::BTreeSet;
use std::fs;
use std::io::ErrorKind;
use std::path::Path;
use std::process::Command;

#[derive(Debug, Deserialize, Default)]
pub struct FlatpakManifest {
    #[serde(default)]
    pub packages: Vec<String>,
}

#[derive(Debug, Default)]
pub struct FlatpakDiff {
    pub added: BTreeSet<String>,
    pub removed: BTreeSet<String>,
}

impl FlatpakDiff {
    pub fn is_empty(&self) -> bool {
        self.added.is_empty() && self.removed.is_empty()
    }
}

/// /etc/flatpak/manifest.json の新旧差分を比較して表示する
pub fn diff_flatpak(_old_etc: &Path, new_etc: &Path) -> Result<FlatpakDiff> {
    let new_path = new_etc.join("flatpak/manifest.json");

    // Flatpakが無効なら同期は走らないので、何も削除されない
    if !new_path.exists() {
        return Ok(FlatpakDiff::default());
    }

    let manifest: FlatpakManifest = read_json_or_default(&new_path)?;
    let desired: BTreeSet<String> = manifest.packages.into_iter().collect();

    let Some(actual) = installed_system_apps() else {
        println!("{}", "[Flatpak Packages]".bold());
        println!("  (skipped: unable to inspect installed system flatpaks)");
        return Ok(FlatpakDiff::default());
    };

    let diff = FlatpakDiff {
        added: desired.difference(&actual).cloned().collect(),
        removed: actual.difference(&desired).cloned().collect(),
    };

    render_diff(&diff, "  ");

    Ok(diff)
}

fn installed_system_apps() -> Option<BTreeSet<String>> {
    let output = match Command::new("flatpak")
        .args(["list", "--system", "--app", "--columns=application"])
        .output()
    {
        Ok(output) => output,
        // 初めて有効化する時はまだコマンドがない
        Err(e) if e.kind() == ErrorKind::NotFound => return Some(BTreeSet::new()),
        Err(e) => {
            eprintln!("warning: failed to run flatpak: {e}");
            return None;
        }
    };

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        eprintln!(
            "warning: flatpak list failed ({}): {}",
            output.status,
            stderr.trim()
        );
        return None;
    }

    Some(
        String::from_utf8_lossy(&output.stdout)
            .lines()
            .map(str::trim)
            .filter(|line| !line.is_empty())
            .map(str::to_owned)
            .collect(),
    )
}

fn render_diff(diff: &FlatpakDiff, indent: &str) {
    println!("{}", "[Flatpak Packages]".bold());

    if diff.is_empty() {
        println!("{}(no changes)", indent);
        return;
    }

    if !diff.added.is_empty() {
        let items: Vec<String> = diff.added.iter().map(|s| s.green().to_string()).collect();
        println!(
            "{}{}: {}",
            indent,
            format!("Added ({})", items.len()).green().bold(),
            items.join(", ")
        );
    }

    if !diff.removed.is_empty() {
        let items: Vec<String> = diff.removed.iter().map(|s| s.red().to_string()).collect();
        println!(
            "{}{}: {}",
            indent,
            format!("Removed ({})", items.len()).red().bold(),
            items.join(", ")
        );
    }
}

fn read_json_or_default<T: for<'de> Deserialize<'de> + Default>(path: &Path) -> Result<T> {
    if !path.exists() {
        return Ok(T::default());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;
    serde_json::from_str(&data).with_context(|| format!("failed to parse {}", path.display()))
}
