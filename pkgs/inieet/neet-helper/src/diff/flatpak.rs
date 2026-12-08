use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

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
pub fn diff_flatpak(old_etc: &Path, new_etc: &Path) -> Result<FlatpakDiff> {
    let old_path = old_etc.join("flatpak/manifest.json");
    let new_path = new_etc.join("flatpak/manifest.json");

    if !old_path.exists() && !new_path.exists() {
        return Ok(FlatpakDiff::default());
    }

    let old_manifest: FlatpakManifest = read_json_or_default(&old_path)?;
    let new_manifest: FlatpakManifest = read_json_or_default(&new_path)?;

    let old_set: BTreeSet<String> = old_manifest.packages.into_iter().collect();
    let new_set: BTreeSet<String> = new_manifest.packages.into_iter().collect();

    let diff = FlatpakDiff {
        added: new_set.difference(&old_set).cloned().collect(),
        removed: old_set.difference(&new_set).cloned().collect(),
    };

    render_diff(&diff, "  ");

    Ok(diff)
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
