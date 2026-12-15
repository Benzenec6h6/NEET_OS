use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::Path;

#[derive(Debug, Deserialize, PartialEq, Eq, Clone)]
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

fn default_root() -> String {
    "root".to_string()
}

pub fn diff_cgroups(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    println!("{}", "[cgroup v2 Plan]".bold());

    let old_map = load_cgroup_plan(&old_etc.join("cgroup-plan.json"))?;
    let new_map = load_cgroup_plan(&new_etc.join("cgroup-plan.json"))?;

    let mut changed = false;
    let mut warn_subtree = false;
    let mut warn_removed = false;

    // 1. 追加 & 変更の検出
    for (path, n) in &new_map {
        match old_map.get(path) {
            None => {
                changed = true;
                println!(
                    "  {} [cgroup] {} ({}:{})",
                    "[+]".green().bold(),
                    path,
                    n.user,
                    n.group
                );
            }
            Some(o) => {
                // 所有者の変更
                if o.user != n.user || o.group != n.group {
                    changed = true;
                    println!(
                        "  {} [cgroup] {}: owner ({}:{} -> {}:{})",
                        "[~]".yellow().bold(),
                        path,
                        o.user,
                        o.group,
                        n.user,
                        n.group
                    );
                }

                // subtree_control の変更
                if o.subtree_control != n.subtree_control {
                    changed = true;
                    warn_subtree = true;
                    println!(
                        "  {} [cgroup] {}: subtree_control ({} -> {})",
                        "[~]".yellow().bold(),
                        path,
                        o.subtree_control.as_deref().unwrap_or("(none)"),
                        n.subtree_control.as_deref().unwrap_or("(none)")
                    );
                }

                // settings の変更
                let all_keys: std::collections::BTreeSet<_> =
                    o.settings.keys().chain(n.settings.keys()).collect();
                for key in all_keys {
                    let old_val = o.settings.get(key);
                    let new_val = n.settings.get(key);
                    if old_val != new_val {
                        changed = true;
                        println!(
                            "  {} [cgroup] {}: {} ({} -> {})",
                            "[~]".yellow().bold(),
                            path,
                            key,
                            old_val.map(|s| s.as_str()).unwrap_or("(unset)"),
                            new_val.map(|s| s.as_str()).unwrap_or("(unset)")
                        );
                    }
                }
            }
        }
    }

    // 2. 削除の検出
    for (path, _) in &old_map {
        if !new_map.contains_key(path) {
            changed = true;
            warn_removed = true;
            println!("  {} [cgroup] {}", "[-]".red().bold(), path);
        }
    }

    if !changed {
        println!("  (no changes)");
    } else {
        // 必要に応じてヒントを表示
        if warn_subtree {
            println!(
                "    {}",
                "⚠️  Note: Changing subtree_control on active cgroups may require a reboot or service restart."
                    .yellow()
            );
        }
        if warn_removed {
            println!(
                "    {}",
                "⚠️  Note: Removed cgroups holding active processes will stay alive until reboot."
                    .yellow()
            );
        }
    }

    Ok(changed)
}

fn load_cgroup_plan(path: &Path) -> Result<BTreeMap<String, CgroupPlanEntry>> {
    if !path.exists() {
        return Ok(BTreeMap::new());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;
    let list: Vec<CgroupPlanEntry> = serde_json::from_str(&data)
        .with_context(|| format!("failed to parse {}", path.display()))?;

    Ok(list
        .into_iter()
        .map(|entry| (entry.path.clone(), entry))
        .collect())
}
