use anyhow::{Context, Result};
use colored::*;
use neet_core::manifest::Core;
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs;
use std::path::Path;

/// 宣言的サービス差分
#[derive(Debug, Default)]
pub struct ServiceDiff {
    pub added: BTreeSet<String>,
    pub removed: BTreeSet<String>,
    pub modified: BTreeMap<String, Vec<&'static str>>, // サービス名 -> 変更理由一覧
}

impl ServiceDiff {
    pub fn is_empty(&self) -> bool {
        self.added.is_empty() && self.removed.is_empty() && self.modified.is_empty()
    }
}

pub use neet_core::s6::{
    plan_from, plan_system, read_system_services, read_user_services, OnSwitch, S6Plan,
    S6ServiceMeta, UserMeta,
};

pub fn diff_system_s6(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    println!("{}", "[s6-rc System Services]".bold());
    let old_map: HashMap<String, S6ServiceMeta> =
        read_json_or_empty(&old_etc.join("s6-rc/services.json"))?;
    let new_map: HashMap<String, S6ServiceMeta> =
        read_json_or_empty(&new_etc.join("s6-rc/services.json"))?;

    let diff = compute_service_diff(&old_map, &new_map);
    render_diff(&diff, "  ");
    Ok(!diff.is_empty())
}

pub fn diff_user_s6(old_etc: &Path, new_etc: &Path) -> Result<bool> {
    let old_users: HashMap<String, UserMeta> =
        read_json_or_empty(&old_etc.join("s6-rc/users-services.json"))?;
    let new_users: HashMap<String, UserMeta> =
        read_json_or_empty(&new_etc.join("s6-rc/users-services.json"))?;

    let all_users: BTreeSet<_> = old_users.keys().chain(new_users.keys()).collect();
    let empty_services = HashMap::new();
    let mut changed = false;

    for user in all_users {
        let user_meta = new_users.get(user).or_else(|| old_users.get(user));
        let id_str = match (user_meta.and_then(|u| u.uid), user_meta.and_then(|u| u.gid)) {
            (Some(uid), Some(gid)) => format!(" ({}:{})", uid, gid),
            (Some(uid), None) => format!(" (UID: {})", uid),
            _ => String::new(),
        };

        println!(
            "{}",
            format!("[s6-rc User Services: {}{}]", user, id_str).bold()
        );

        let old_svcs = old_users
            .get(user)
            .map(|u| &u.services)
            .unwrap_or(&empty_services);
        let new_svcs = new_users
            .get(user)
            .map(|u| &u.services)
            .unwrap_or(&empty_services);

        let diff = compute_service_diff(old_svcs, new_svcs);
        render_diff(&diff, "  ");
        render_plan(&plan_from(old_svcs, old_svcs, new_svcs));
        if !diff.is_empty() {
            changed = true;
        }
    }
    Ok(changed)
}

/// 宣言的な差分計算ロジック
pub fn compute_service_diff(
    old_map: &HashMap<String, S6ServiceMeta>,
    new_map: &HashMap<String, S6ServiceMeta>,
) -> ServiceDiff {
    let mut diff = ServiceDiff::default();
    for (name, n) in new_map {
        match old_map.get(name) {
            None if n.r#type != "bundle" => {
                diff.added.insert(name.clone());
            }
            None => {}
            Some(o) => {
                let reasons = detect_changes(o, n);
                if !reasons.is_empty() {
                    diff.modified.insert(name.clone(), reasons);
                }
            }
        }
    }
    for (name, o) in old_map {
        if o.r#type != "bundle" && !new_map.contains_key(name) {
            diff.removed.insert(name.clone());
        }
    }
    diff
}

pub fn render_plan(p: &S6Plan) {
    if !p.restart.is_empty() {
        let items: Vec<_> = p.restart.iter().cloned().collect();
        println!("  {}: {}", "Will restart".yellow().bold(), items.join(", "));
    }
    if !p.held.is_empty() {
        println!(
            "  {}",
            "Held until reboot (new definition not applied)"
                .red()
                .bold()
        );
        for (name, why) in &p.held {
            println!("    {} {}", name.bold(), format!("({why})").dimmed());
        }
    }
}

/// サービスの変更理由を検出する
fn detect_changes(old: &S6ServiceMeta, new: &S6ServiceMeta) -> Vec<&'static str> {
    let mut r = Vec::new();
    if old.r#type != new.r#type {
        r.push("type");
    }
    if old.def_hash != new.def_hash {
        r.push("definition");
    }
    if old.dependencies != new.dependencies {
        r.push("dependencies");
    }
    if old.part_of != new.part_of {
        r.push("part-of");
    }
    if old.contents != new.contents {
        r.push("contents");
    }
    if old.auto_start != new.auto_start {
        r.push("auto-start");
    }
    r
}

/// 表示処理
fn render_diff(diff: &ServiceDiff, indent: &str) {
    if diff.is_empty() {
        println!("{}(no changes)", indent);
        return;
    }

    if !diff.modified.is_empty() {
        let items: Vec<String> = diff
            .modified
            .iter()
            .map(|(svc, reasons)| {
                format!(
                    "{} {}",
                    svc.bold(),
                    format!("({})", reasons.join(", ")).dimmed()
                )
            })
            .collect();
        println!(
            "{}{}: {}",
            indent,
            format!("Modified ({})", items.len()).yellow().bold(),
            items.join(", ")
        );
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

fn read_json_or_empty<T: for<'de> Deserialize<'de> + Default>(path: &Path) -> Result<T> {
    if !path.exists() {
        return Ok(T::default());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;
    serde_json::from_str(&data).with_context(|| format!("failed to parse {}", path.display()))
}
