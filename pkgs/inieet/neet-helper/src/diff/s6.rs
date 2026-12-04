use anyhow::{Context, Result};
use colored::*;
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet, VecDeque};
use std::fs;
use std::path::Path;

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct S6ServiceMeta {
    pub r#type: String,
    #[serde(default)]
    pub dependencies: Vec<String>,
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
    #[serde(default)]
    pub logger_hash: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct UserMeta {
    pub uid: Option<u32>,
    pub gid: Option<u32>,
    pub services: HashMap<String, S6ServiceMeta>,
}

/// 適用（ホットリロード）でも使い回せる差分結果
#[derive(Debug, Default)]
pub struct ServiceDiff {
    pub added: BTreeSet<String>,
    pub removed: BTreeSet<String>,
    pub restarted: BTreeMap<String, Option<String>>, // None = 直接変更, Some(root) = 波及元
}

impl ServiceDiff {
    pub fn is_empty(&self) -> bool {
        self.added.is_empty() && self.removed.is_empty() && self.restarted.is_empty()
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

/// 差分計算ロジック（表示処理から完全に切り離す）
pub fn compute_service_diff(
    old_map: &HashMap<String, S6ServiceMeta>,
    new_map: &HashMap<String, S6ServiceMeta>,
) -> ServiceDiff {
    let mut diff = ServiceDiff::default();
    let mut directly_changed = BTreeSet::new();

    // 1. 追加・直接変更
    for (name, new_meta) in new_map {
        if new_meta.r#type == "bundle" {
            continue;
        }
        match old_map.get(name) {
            None => {
                diff.added.insert(name.clone());
            }
            Some(old_meta) => {
                if is_directly_changed(old_meta, new_meta) {
                    directly_changed.insert(name.clone());
                }
            }
        }
    }

    // 削除
    for (name, old_meta) in old_map {
        if old_meta.r#type == "bundle" {
            continue;
        }
        if !new_map.contains_key(name) {
            diff.removed.insert(name.clone());
        }
    }

    // 2. 逆依存マップの構築 (dep -> このサービスに依存しているサービスのリスト)
    let mut dependents: HashMap<String, Vec<String>> = HashMap::new();
    for (name, meta) in new_map {
        for dep in &meta.dependencies {
            dependents
                .entry(dep.clone())
                .or_default()
                .push(name.clone());
        }
    }

    // 3. BFS による波及追跡 (bundle を通してキューを回す)
    let mut queue = VecDeque::new();
    let mut visited: HashSet<String> = directly_changed.iter().cloned().collect();

    for direct in &directly_changed {
        diff.restarted.insert(direct.clone(), None);
        queue.push_back((direct.clone(), direct.clone()));
    }

    while let Some((curr, root_cause)) = queue.pop_front() {
        if let Some(children) = dependents.get(&curr) {
            for child in children {
                if visited.insert(child.clone()) {
                    let is_bundle = new_map.get(child).is_some_and(|m| m.r#type == "bundle");
                    // bundle でなければ再起動対象に追加
                    if !is_bundle {
                        diff.restarted
                            .insert(child.clone(), Some(root_cause.clone()));
                    }
                    // bundle であっても依存関係は繋ぐため探索キューにはプッシュする
                    queue.push_back((child.clone(), root_cause.clone()));
                }
            }
        }
    }

    diff
}

/// 表示処理
fn render_diff(diff: &ServiceDiff, indent: &str) {
    if diff.is_empty() {
        println!("{}(no changes)", indent);
        return;
    }

    if !diff.restarted.is_empty() {
        let items: Vec<String> = diff
            .restarted
            .iter()
            .map(|(svc, via)| match via {
                Some(cause) => format!("{} {}", svc, format!("(via {})", cause).dimmed()),
                None => svc.bold().to_string(),
            })
            .collect();
        println!(
            "{}{}: {}",
            indent,
            format!("Restarted ({})", items.len()).yellow().bold(),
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

/// 直接的なプロセス再起動が必要な変更かどうか
fn is_directly_changed(old: &S6ServiceMeta, new: &S6ServiceMeta) -> bool {
    old.r#type != new.r#type
        || old.script_hash != new.script_hash
        || old.logger_hash != new.logger_hash
        || old.envdirs != new.envdirs
        || old.load_secrets != new.load_secrets // ← 追加
        || old.part_of != new.part_of           // ← 追加
        || old.notification_fd != new.notification_fd
        || old.format != new.format
    // auto_start, dependencies の変更はプロセスの実行内容自体は変えないため除外
}

fn read_json_or_empty<T: for<'de> Deserialize<'de> + Default>(path: &Path) -> Result<T> {
    if !path.exists() {
        return Ok(T::default());
    }
    let data =
        fs::read_to_string(path).with_context(|| format!("failed to read {}", path.display()))?;
    serde_json::from_str(&data).with_context(|| format!("failed to parse {}", path.display()))
}
