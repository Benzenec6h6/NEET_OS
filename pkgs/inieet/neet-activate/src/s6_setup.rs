use crate::user_group::resolve_uid;
use neet_core::manifest::Core;
use neet_core::s6;
use std::collections::BTreeSet;
use std::fs;
use std::io;
use std::io::Write;
use std::os::unix::fs::{fchown, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;

/// 変換ファイルをユーザーの runtime dir に作る。
/// ユーザーが書ける場所に root が書くので、既存のものは消して O_EXCL で作り、
/// 所有者の変更は fd に対して行う(symlink を踏ませない)。
fn write_conv(runtime: &str, uid: u32, restart: &BTreeSet<String>) -> io::Result<PathBuf> {
    let body = s6::conv_body(restart)?;
    let path = PathBuf::from(format!("{runtime}/neet-s6-conv"));
    let _ = fs::remove_file(&path);
    let mut f = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)?;
    fchown(&f, Some(uid), None)?;
    f.write_all(body.as_bytes())?;
    Ok(path)
}

/// 稼働中のユーザーセッションがあれば、ユーザー権限で DB を同期して s6-rc-update する。
/// ログインしていないユーザーは次回ログイン時に user-session.sh が同期するので何もしない。
pub fn setup_user_s6(is_switch: bool, old: Option<&Core>, new: &Core) -> io::Result<()> {
    if !is_switch {
        return Ok(());
    }
    let etc_users_dir = Path::new("/etc/s6-rc/users");
    if !etc_users_dir.exists() {
        return Ok(());
    }
    let plans = s6::plan_users(old, new);

    for entry in fs::read_dir(etc_users_dir)? {
        let entry = entry?;
        let user_name = entry.file_name().into_string().unwrap_or_default();
        if !entry.path().join("compiled").exists() {
            continue;
        }
        let Some(uid) = resolve_uid(&user_name) else {
            eprintln!("neet-activate: [s6] warning: unknown user {user_name}");
            continue;
        };
        let runtime = format!("/run/user/{uid}");
        if !Path::new(&format!("{runtime}/s6-rc")).exists() {
            continue;
        }

        // 差分から変換ファイルを準備
        let conv = plans
            .get(&user_name)
            .filter(|p| !p.restart.is_empty())
            .and_then(|p| match write_conv(&runtime, uid, &p.restart) {
                Ok(path) => Some(path),
                Err(e) => {
                    eprintln!("neet-activate: [s6] warning: conversion file for {user_name}: {e}");
                    None
                }
            });

        // ユーザー権限でセッションを更新 (1回だけ実行)
        println!("neet-activate: [s6] updating live session for {user_name} (UID: {uid})...");
        let mut cmd = Command::new("s6-setuidgid");
        cmd.arg(&user_name)
            .arg("/bin/neet-user-s6-sync")
            .arg("update")
            .env("XDG_RUNTIME_DIR", &runtime);
        if let Some(p) = &conv {
            cmd.env("NEET_S6_CONV", p);
        }
        let status = cmd.status();

        // 一時ファイルを削除
        if let Some(p) = conv {
            let _ = fs::remove_file(p);
        }

        match status {
            Ok(s) if s.success() => {}
            Ok(s) => eprintln!("neet-activate: [s6] warning: sync for {user_name} exited with {s}"),
            Err(e) => {
                eprintln!("neet-activate: [s6] warning: failed to run sync for {user_name}: {e}")
            }
        }
    }
    Ok(())
}
