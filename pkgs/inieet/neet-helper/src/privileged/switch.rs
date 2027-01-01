use super::{install_bootloader, run, secrets, set_profile, validate_toplevel};
use anyhow::{Context, Result};
use neet_core::manifest::{self, Core};
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

/// これが変わったら、実行中カーネルの modprobe / firmware ロードを壊さないよう
/// modules・firmware のリンクを booted のまま据え置く
const KERNEL_BOUND_KEYS: &[&str] = &["kernel", "modules", "firmware"];

/// 変換ファイルを書く。対象が空なら None
fn write_conv_file(restart: &BTreeSet<String>) -> Result<Option<PathBuf>> {
    if restart.is_empty() {
        return Ok(None);
    }
    let body = neet_core::s6::conv_body(restart)?;
    fs::create_dir_all("/run/neet")?;
    let path = PathBuf::from(format!("/run/neet/s6-conv.{}", std::process::id()));
    fs::write(&path, body)?;
    Ok(Some(path))
}

pub(super) fn boot(toplevel: &Path) -> Result<()> {
    let toplevel = validate_toplevel(toplevel)?;
    Core::load(&toplevel).context("not a valid NEET OS toplevel")?;
    set_profile(&toplevel)?;
    install_bootloader(&toplevel)?;
    println!("==> [neet] Boot configuration updated. Will take effect on next reboot.");
    Ok(())
}

pub(super) fn switch(toplevel: &Path, force: bool) -> Result<()> {
    let toplevel = validate_toplevel(toplevel)?;
    let core = Core::load(&toplevel).context("not a valid NEET OS toplevel")?;

    // 1. 判定(何も変更する前に)
    let changes = crate::diff::boot_changes(&core);
    let reboot_reason = crate::diff::reboot_labels(&changes);
    let kernel_bound = !force
        && changes
            .iter()
            .any(|c| KERNEL_BOUND_KEYS.contains(&c.key.as_str()));
    let current = manifest::current().ok();
    let booted = manifest::booted().ok();
    let secret_diff = current
        .as_ref()
        .map(|c| crate::diff::secrets::compute_diff(&c.etc(), &core.etc()))
        .transpose()?
        .unwrap_or_default();
    let mut s6_plan = crate::diff::s6::plan_system(current.as_ref(), booted.as_ref(), &core);

    // 2. プロファイルとブートローダー
    set_profile(&toplevel)?;
    install_bootloader(&toplevel)?;

    // 3. userspace の live switch
    println!("==> [neet] Activating live configuration...");
    let mut c = Command::new("neet-activate");
    c.arg("switch").arg(&core.path);
    if kernel_bound {
        c.arg("--keep-booted-kernel-bound");
    }
    run(c)?;

    // 3.5. secrets の差分復号（失敗しても switch は止めず held へ回す）
    match secrets::sync_secrets_on_switch(current.as_ref(), &core, &secret_diff) {
        Ok(true) if !secret_diff.affected_services.is_empty() => {
            let cur_svcs = current
                .as_ref()
                .map(|c| neet_core::s6::read_system_services(&c.etc()).unwrap_or_default())
                .unwrap_or_default();
            let new_svcs = neet_core::s6::read_system_services(&core.etc()).unwrap_or_default();
            let (extra_restart, extra_held) = neet_core::s6::filter_extra_restarts(
                &cur_svcs,
                &new_svcs,
                &secret_diff.affected_services,
            );
            s6_plan.restart.extend(extra_restart);
            for (n, why) in extra_held {
                s6_plan.held.entry(n).or_insert(why);
            }
        }
        Ok(_) => {}
        Err(e) => {
            eprintln!("==> [neet] warning: failed to sync secrets: {e}");
            for svc in &secret_diff.affected_services {
                s6_plan
                    .held
                    .entry(svc.clone())
                    .or_insert_with(|| "secret sync failed; reboot required".to_string());
            }
            if secret_diff.affected_services.is_empty() && !secret_diff.is_empty() {
                s6_plan
                    .held
                    .entry("secrets".to_string())
                    .or_insert_with(|| "secret sync failed; reboot required".to_string());
            }
        }
    }

    // 4. s6-rc-update(neet-activate で /etc が更新された後に走る)
    let live_s6 = Path::new("/run/s6-rc");
    if let Some(s6_db) = core.s6_rc() {
        if live_s6.exists() {
            println!("==> [neet] Updating system s6-rc service database...");
            let conv = write_conv_file(&s6_plan.restart)?;
            let mut c = Command::new("s6-rc-update");
            c.args(["-l", "/run/s6-rc"]);
            if let Some(p) = &conv {
                c.arg("-f").arg(p);
            }
            c.arg(&s6_db);
            let r = run(c);
            if let Some(p) = conv {
                let _ = fs::remove_file(p);
            }
            r.context("activation succeeded but s6-rc-update failed")?;
        }
    }

    // 5. 完了通知
    match reboot_reason {
        Some(reason) => {
            println!("--------------------------------------------------");
            println!("==> [neet] Userspace switched successfully!");
            println!(" ⚠️  Reboot required to apply: {}", reason);
            println!("--------------------------------------------------");
        }
        None => {
            println!("==> [neet] Successfully switched to new configuration!");
        }
    }

    if !s6_plan.held.is_empty() {
        println!(" ⏳ Held services (applied at next reboot):");
        for (n, why) in &s6_plan.held {
            println!("    * {n} ({why})");
        }
    }

    Ok(())
}
