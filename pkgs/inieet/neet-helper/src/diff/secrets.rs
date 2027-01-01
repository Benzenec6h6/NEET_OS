use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::Path;

#[derive(Debug, Deserialize, Default)]
pub struct SecretsManifest {
    #[serde(default)]
    pub secrets: Vec<SecretEntry>,
}

#[derive(Debug, Deserialize, PartialEq, Eq)]
pub struct SecretEntry {
    pub name: String,
    pub encrypted_file: String,
    pub owner: String,
    pub group: String,
    pub mode: u32,
    pub path: Option<String>,
    pub env: Option<EnvConfig>,
}

#[derive(Debug, Deserialize, PartialEq, Eq)]
pub struct EnvConfig {
    pub service: String,
    pub var: String,
}

#[derive(Debug, Default)]
pub struct SecretsDiff {
    pub added: BTreeSet<String>,
    pub removed: BTreeSet<String>,
    pub modified: BTreeMap<String, Vec<String>>,
    pub affected_services: BTreeSet<String>,
}

impl SecretsDiff {
    pub fn is_empty(&self) -> bool {
        self.added.is_empty() && self.removed.is_empty() && self.modified.is_empty()
    }
}

/// /etc/secrets-manifest.json の新旧差分を比較して表示する
/// (inInitrd = true の Stage 1 シークレットはマニフェストに含まれない)
pub fn diff_secrets(old_etc: &Path, new_etc: &Path) -> Result<SecretsDiff> {
    let old_path = old_etc.join("secrets-manifest.json");
    let new_path = new_etc.join("secrets-manifest.json");

    if !old_path.exists() && !new_path.exists() {
        return Ok(SecretsDiff::default());
    }

    let old_manifest: SecretsManifest = read_json_or_default(&old_path)?;
    let new_manifest: SecretsManifest = read_json_or_default(&new_path)?;

    let old_map: BTreeMap<String, SecretEntry> = old_manifest
        .secrets
        .into_iter()
        .map(|s| (s.name.clone(), s))
        .collect();
    let new_map: BTreeMap<String, SecretEntry> = new_manifest
        .secrets
        .into_iter()
        .map(|s| (s.name.clone(), s))
        .collect();

    let mut diff = SecretsDiff::default();

    for name in new_map.keys() {
        if !old_map.contains_key(name) {
            diff.added.insert(name.clone());
        }
    }

    for name in old_map.keys() {
        if !new_map.contains_key(name) {
            diff.removed.insert(name.clone());
        }
    }

    for (name, new_entry) in &new_map {
        let Some(old_entry) = old_map.get(name) else {
            continue;
        };

        let changes = describe_changes(name, old_entry, new_entry);
        if !changes.is_empty() {
            diff.modified.insert(name.clone(), changes);
        }
    }

    render_diff(&diff, "  ");

    Ok(diff)
}

pub fn compute_diff(old_etc: &Path, new_etc: &Path) -> Result<SecretsDiff> {
    let old_path = old_etc.join("secrets-manifest.json");
    let new_path = new_etc.join("secrets-manifest.json");

    if !old_path.exists() && !new_path.exists() {
        return Ok(SecretsDiff::default());
    }

    let old_manifest: SecretsManifest = read_json_or_default(&old_path)?;
    let new_manifest: SecretsManifest = read_json_or_default(&new_path)?;

    let old_map: BTreeMap<String, SecretEntry> = old_manifest
        .secrets
        .into_iter()
        .map(|s| (s.name.clone(), s))
        .collect();
    let new_map: BTreeMap<String, SecretEntry> = new_manifest
        .secrets
        .into_iter()
        .map(|s| (s.name.clone(), s))
        .collect();

    let mut diff = SecretsDiff::default();

    for (name, new_entry) in &new_map {
        if !old_map.contains_key(name) {
            diff.added.insert(name.clone());
            if let Some(env) = &new_entry.env {
                diff.affected_services.insert(env.service.clone());
            }
        }
    }

    for (name, old_entry) in &old_map {
        if !new_map.contains_key(name) {
            diff.removed.insert(name.clone());
            if let Some(env) = &old_entry.env {
                diff.affected_services.insert(env.service.clone());
            }
        }
    }

    for (name, new_entry) in &new_map {
        let Some(old_entry) = old_map.get(name) else {
            continue;
        };
        let changes = describe_changes(name, old_entry, new_entry);
        if !changes.is_empty() {
            diff.modified.insert(name.clone(), changes);
            if let Some(env) = &old_entry.env {
                diff.affected_services.insert(env.service.clone());
            }
            if let Some(env) = &new_entry.env {
                diff.affected_services.insert(env.service.clone());
            }
        }
    }

    Ok(diff)
}

fn describe_changes(name: &str, old: &SecretEntry, new: &SecretEntry) -> Vec<String> {
    let mut changes = Vec::new();

    if old.encrypted_file != new.encrypted_file {
        changes.push("content updated".to_string());
    }

    if old.path != new.path {
        changes.push(format!(
            "path: {} -> {}",
            display_path(name, &old.path),
            display_path(name, &new.path)
        ));
    }

    if old.owner != new.owner {
        changes.push(format!("owner: {} -> {}", old.owner, new.owner));
    }

    if old.group != new.group {
        changes.push(format!("group: {} -> {}", old.group, new.group));
    }

    if old.mode != new.mode {
        changes.push(format!("mode: {:04o} -> {:04o}", old.mode, new.mode));
    }

    if old.env != new.env {
        changes.push(format!(
            "env: {} -> {}",
            display_env(&old.env),
            display_env(&new.env)
        ));
    }

    changes
}

fn display_path(name: &str, path: &Option<String>) -> String {
    match path {
        Some(p) => p.clone(),
        None => format!("/run/secrets/by-name/{name} (default)"),
    }
}

fn display_env(env: &Option<EnvConfig>) -> String {
    match env {
        Some(e) => format!("{}:{}", e.service, e.var),
        None => "(none)".to_string(),
    }
}

fn render_diff(diff: &SecretsDiff, indent: &str) {
    println!("{}", "[Secrets]".bold());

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

    if !diff.modified.is_empty() {
        println!(
            "{}{}:",
            indent,
            format!("Modified ({})", diff.modified.len())
                .yellow()
                .bold()
        );
        for (name, changes) in &diff.modified {
            println!("{}  {}: {}", indent, name.yellow(), changes.join(", "));
        }
    }

    // system.s6-rc.services.secrets.onSwitch = "never" のため
    println!(
        "{}",
        format!("{}(onSwitch=never: reboot required to apply)", indent).dimmed()
    );
}

fn read_json_or_default<T: for<'de> Deserialize<'de> + Default>(path: &Path) -> Result<T> {
    if !path.exists() {
        return Ok(T::default());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;
    serde_json::from_str(&data).with_context(|| format!("failed to parse {}", path.display()))
}
