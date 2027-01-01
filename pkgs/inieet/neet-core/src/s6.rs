use crate::manifest::Core;
use serde::Deserialize;
use serde::de::DeserializeOwned;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs;
use std::io;
use std::path::Path;

#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "kebab-case")]
pub enum OnSwitch {
    #[default]
    RestartIfChanged,
    Always,
    Never,
}

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct S6ServiceMeta {
    pub r#type: String,
    pub dependencies: Vec<String>,
    pub auto_start: bool,
    pub part_of: Vec<String>,
    pub contents: Vec<String>,
    pub load_secrets: bool,
    pub envdirs: Vec<String>,
    pub format: Option<String>,
    pub on_switch: OnSwitch,
    pub def_hash: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct UserMeta {
    pub uid: Option<u32>,
    pub gid: Option<u32>,
    pub services: HashMap<String, S6ServiceMeta>,
}

fn read_json_or_default<T: DeserializeOwned + Default>(path: &Path) -> io::Result<T> {
    if !path.exists() {
        return Ok(T::default());
    }
    let s = fs::read_to_string(path)?;
    serde_json::from_str(&s).map_err(|e| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("{}: {e}", path.display()),
        )
    })
}

pub fn read_system_services(etc: &Path) -> io::Result<HashMap<String, S6ServiceMeta>> {
    read_json_or_default(&etc.join("s6-rc/services.json"))
}

pub fn read_user_services(etc: &Path) -> io::Result<HashMap<String, UserMeta>> {
    read_json_or_default(&etc.join("s6-rc/users-services.json"))
}

/// switch 時の s6 の扱い
#[derive(Debug, Default)]
pub struct S6Plan {
    /// 変換ファイルで restart を指示するサービス
    pub restart: BTreeSet<String>,
    /// 再起動できず、新定義がまだ反映されていないサービス -> 理由
    pub held: BTreeMap<String, String>,
}

pub fn plan_system(current: Option<&Core>, booted: Option<&Core>, new: &Core) -> S6Plan {
    let load = |c: Option<&Core>| {
        c.map(|c| read_system_services(&c.etc()).unwrap_or_default())
            .unwrap_or_default()
    };
    plan_from(&load(current), &load(booted), &load(Some(new)))
}

/// ユーザーごとの計画。user には booted 相当の基準が無いので、
/// held は「今回の switch で変わったが再起動しないもの」だけを指す。
pub fn plan_users(old: Option<&Core>, new: &Core) -> BTreeMap<String, S6Plan> {
    let load = |c: &Core| read_user_services(&c.etc()).unwrap_or_default();
    let old_users = old.map(load).unwrap_or_default();
    load(new)
        .into_iter()
        .map(|(user, m)| {
            let cur = old_users
                .get(&user)
                .map(|u| u.services.clone())
                .unwrap_or_default();
            let plan = plan_from(&cur, &cur, &m.services);
            (user, plan)
        })
        .collect()
}

pub fn plan_from(
    cur: &HashMap<String, S6ServiceMeta>,
    boot: &HashMap<String, S6ServiceMeta>,
    new: &HashMap<String, S6ServiceMeta>,
) -> S6Plan {
    let frozen = frozen_services(new);
    let mut plan = S6Plan::default();

    for (name, n) in new {
        if n.r#type == "bundle" {
            continue;
        }
        if let Some(why) = frozen.get(name) {
            if boot
                .get(name)
                .is_some_and(|b| b.r#type != "bundle" && b.def_hash != n.def_hash)
            {
                plan.held.insert(name.clone(), why.clone());
            }
            continue;
        }
        // 旧 live に atomic で存在するものだけが変換ファイルの対象
        let Some(c) = cur.get(name).filter(|c| c.r#type != "bundle") else {
            continue;
        };
        let changed = c.def_hash != n.def_hash || c.r#type != n.r#type;
        if n.on_switch == OnSwitch::Always || (n.on_switch == OnSwitch::RestartIfChanged && changed)
        {
            plan.restart.insert(name.clone());
        }
    }
    plan
}

/// contents / partOf に入る名前はログ付きだと "<name>-pipeline"
fn entry_service(n: &str) -> &str {
    n.strip_suffix("-pipeline").unwrap_or(n)
}

/// バンドルのメンバー: 自身の contents と、partOf で参加しているサービス
fn members<'a>(svcs: &'a HashMap<String, S6ServiceMeta>, bundle: &str) -> Vec<&'a str> {
    let mut v: Vec<&str> = svcs
        .get(bundle)
        .map(|b| b.contents.iter().map(|c| entry_service(c)).collect())
        .unwrap_or_default();
    v.extend(
        svcs.iter()
            .filter(|(_, m)| m.part_of.iter().any(|b| b == bundle))
            .map(|(n, _)| n.as_str()),
    );
    v
}

/// 再起動してはいけないサービス: `never` 本体と、`never` が(推移的に)依存する先。
/// 依存先を再起動すると s6-rc-update の伝播で `never` 側も再起動されてしまうため。
fn frozen_services(svcs: &HashMap<String, S6ServiceMeta>) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for (root, m) in svcs.iter().filter(|(_, m)| m.on_switch == OnSwitch::Never) {
        out.entry(root.clone())
            .or_insert_with(|| "on-switch = never".to_string());

        let mut stack: Vec<&str> = m.dependencies.iter().map(|d| entry_service(d)).collect();
        if m.r#type == "bundle" {
            stack.extend(members(svcs, root));
        }

        let mut seen = HashSet::new();
        while let Some(d) = stack.pop() {
            if !seen.insert(d) {
                continue;
            }
            out.entry(d.to_string())
                .or_insert_with(|| format!("required by {root} (on-switch = never)"));

            let dm = svcs.get(d);
            if let Some(dm) = dm {
                stack.extend(dm.dependencies.iter().map(|x| entry_service(x)));
            }
            // 宣言のないバンドル(partOf だけで作られるもの)も展開する
            if dm.map_or(true, |m| m.r#type == "bundle") {
                stack.extend(members(svcs, d));
            }
        }
    }
    out
}

/// 追加の restart 候補を、s6 の制約（bundle 除外・current に存在・frozen 除外）に通して振り分ける
pub fn filter_extra_restarts(
    cur: &HashMap<String, S6ServiceMeta>,
    new: &HashMap<String, S6ServiceMeta>,
    candidates: &BTreeSet<String>,
) -> (BTreeSet<String>, BTreeMap<String, String>) {
    let frozen = frozen_services(new);
    let mut restart = BTreeSet::new();
    let mut held = BTreeMap::new();

    for name in candidates {
        let Some(n) = new.get(name) else {
            continue;
        };
        if n.r#type == "bundle" {
            continue;
        }
        if let Some(why) = frozen.get(name) {
            held.insert(name.clone(), format!("secret changed, but {why}"));
            continue;
        }
        // 旧 live に存在するサービスだけが変換ファイルの対象
        if cur.get(name).is_some_and(|c| c.r#type != "bundle") {
            restart.insert(name.clone());
        }
    }

    (restart, held)
}

/// s6-rc-update の変換ファイルの本文。名前は execline のレキサに渡るので厳しく検査する
pub fn conv_body(restart: &BTreeSet<String>) -> io::Result<String> {
    let mut s = String::new();
    for n in restart {
        if n.is_empty()
            || !n
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || "-_.@".contains(c))
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("unsafe s6 service name: {n}"),
            ));
        }
        s.push_str(&format!("{n} restart\n"));
    }
    Ok(s)
}
