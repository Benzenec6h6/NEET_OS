use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

#[derive(Debug, Deserialize, PartialEq, Eq, Clone)]
pub struct MountItem {
    pub device: String,
    #[serde(rename = "mountPoint")]
    pub mount_point: String,
    #[serde(rename = "fsType")]
    pub fs_type: String,
    #[serde(default)]
    pub options: Vec<String>,
    #[serde(rename = "alreadyMounted", default)]
    pub already_mounted: bool,
    #[serde(rename = "isFile", default)]
    pub is_file: bool,
}

impl MountItem {
    fn is_bind(&self) -> bool {
        self.options.iter().any(|o| o == "bind")
    }

    fn kind_label(&self) -> &str {
        if self.is_bind() {
            if self.is_file {
                "bind:file"
            } else {
                "bind:dir"
            }
        } else {
            &self.fs_type
        }
    }

    fn detail_str(&self) -> String {
        if self.is_bind() {
            format!("from {}", self.device)
        } else {
            let opts = if self.options.is_empty() {
                "".to_string()
            } else {
                format!(" ({})", self.options.join(","))
            };
            format!("{} on {}{}", self.fs_type, self.device, opts)
        }
    }
}

pub fn diff_mount_plan(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    println!("{}", "[Mounts & Filesystems]".bold());

    let old_plan = load_mount_plan(&old_etc.join("mount-plan.json"))?;
    let new_plan = load_mount_plan(&new_etc.join("mount-plan.json"))?;

    let mut has_diff = false;

    // 1. 追加 & 変更
    for (mp, n) in &new_plan {
        match old_plan.get(mp) {
            None => {
                has_diff = true;
                let stage_hint = if n.already_mounted { " [stage1]" } else { "" };
                println!(
                    "  {} [{}] {} ({}){}",
                    "[+]".green().bold(),
                    n.kind_label(),
                    mp.bold(),
                    n.detail_str(),
                    stage_hint.cyan()
                );
            }
            Some(o) if o != n => {
                has_diff = true;
                println!(
                    "  {} [{}] {}",
                    "[~]".yellow().bold(),
                    n.kind_label(),
                    mp.bold()
                );
                if o.device != n.device {
                    println!("      device:  {} -> {}", o.device.red(), n.device.green());
                }
                if o.fs_type != n.fs_type {
                    println!(
                        "      fsType:  {} -> {}",
                        o.fs_type.red(),
                        n.fs_type.green()
                    );
                }
                if o.options != n.options {
                    println!(
                        "      options: [{}] -> [{}]",
                        o.options.join(",").red(),
                        n.options.join(",").green()
                    );
                }
                if o.already_mounted != n.already_mounted {
                    println!(
                        "      stage:   {} -> {}",
                        if o.already_mounted {
                            "stage1"
                        } else {
                            "stage2"
                        },
                        if n.already_mounted {
                            "stage1"
                        } else {
                            "stage2"
                        }
                    );
                }
                if o.is_file != n.is_file {
                    println!("      isFile:  {} -> {}", o.is_file, n.is_file);
                }
            }
            _ => {}
        }
    }

    // 2. 削除
    for (mp, o) in &old_plan {
        if !new_plan.contains_key(mp) {
            has_diff = true;
            println!(
                "  {} [{}] {} ({})",
                "[-]".red().bold(),
                o.kind_label(),
                mp,
                o.detail_str()
            );
        }
    }

    if !has_diff {
        println!("  (no changes)");
    }
    Ok(has_diff)
}

fn load_mount_plan(path: &Path) -> Result<BTreeMap<String, MountItem>> {
    if !path.exists() {
        return Ok(BTreeMap::new());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;

    let map: BTreeMap<String, MountItem> = serde_json::from_str(&data)
        .with_context(|| format!("failed to parse {}", path.display()))?;

    Ok(map)
}
