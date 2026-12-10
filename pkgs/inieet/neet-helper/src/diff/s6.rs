use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::path::Path;

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct S6ServiceMeta {
    pub r#type: String,
    #[serde(default)]
    pub dependencies: Vec<String>,
    #[serde(default)]
    pub auto_start: bool,
    #[serde(default)]
    pub part_of: Vec<String>,
    #[serde(default)]
    pub load_secrets: bool,
    #[serde(default)]
    pub envdirs: Vec<String>,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub notification_fd: Option<i64>,
    pub script_hash: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct UserMeta {
    pub uid: Option<u32>,
    pub gid: Option<u32>,
    pub services: HashMap<String, S6ServiceMeta>,
}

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

    // 1. 追加・変更の検出
    for (name, new_meta) in new_map {
        if new_meta.r#type == "bundle" {
            continue;
        }
        match old_map.get(name) {
            None => {
                diff.added.insert(name.clone());
            }
            Some(old_meta) => {
                let reasons = detect_changes(old_meta, new_meta);
                if !reasons.is_empty() {
                    diff.modified.insert(name.clone(), reasons);
                }
            }
        }
    }

    // 2. 削除の検出
    for (name, old_meta) in old_map {
        if old_meta.r#type == "bundle" {
            continue;
        }
        if !new_map.contains_key(name) {
            diff.removed.insert(name.clone());
        }
    }

    diff
}

/// サービスの変更理由を検出する
fn detect_changes(old: &S6ServiceMeta, new: &S6ServiceMeta) -> Vec<&'static str> {
    let mut reasons = Vec::new();

    if old.r#type != new.r#type {
        reasons.push("type");
    }
    if old.script_hash != new.script_hash {
        reasons.push("script");
    }
    if old.dependencies != new.dependencies {
        reasons.push("dependencies");
    }
    if old.envdirs != new.envdirs {
        reasons.push("envdirs");
    }
    if old.load_secrets != new.load_secrets {
        reasons.push("secrets");
    }
    if old.part_of != new.part_of {
        reasons.push("part-of");
    }
    if old.auto_start != new.auto_start {
        reasons.push("auto-start");
    }
    if old.notification_fd != new.notification_fd {
        reasons.push("notification-fd");
    }

    reasons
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
