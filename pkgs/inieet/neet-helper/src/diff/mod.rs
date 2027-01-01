pub mod cgroup;
pub mod flatpak;
pub mod kernel_modules;
pub mod mount;
pub mod packages;
pub mod s6;
pub mod secrets;
pub mod state;

use anyhow::Result;
use colored::*;
use neet_core::manifest::Core;
use neet_core::manifest::{self, Change, Impact};
use std::collections::BTreeSet;

/// booted との差。booted が読めない(旧 schema など)場合は採用のための再起動を促す
pub fn boot_changes(new: &Core) -> Vec<Change> {
    match manifest::booted() {
        Ok(b) => new.manifest.boot_changes(&b.manifest),
        Err(e) => vec![Change {
            key: "booted".into(),
            impact: Impact::Reboot,
            label: format!("Booted system manifest unreadable ({e}); reboot to adopt"),
        }],
    }
}

pub fn reboot_labels(changes: &[Change]) -> Option<String> {
    let labels: BTreeSet<&str> = changes
        .iter()
        .filter(|c| c.impact == Impact::Reboot)
        .map(|c| c.label.as_str())
        .collect();
    (!labels.is_empty()).then(|| labels.into_iter().collect::<Vec<_>>().join(", "))
}

pub fn print_full_diff(old_core: Option<&Core>, new_core: &Core) -> Result<()> {
    println!("\n{}", "=== NEET OS Configuration Diff ===".bold().cyan());
    let booted = neet_core::manifest::booted().ok();

    if let Some(old) = old_core {
        packages::diff_packages(&old.system_path(), &new_core.system_path())?;
        println!();
        mount::diff_mount_plan(&old.etc(), &new_core.etc())?;
        println!();
        cgroup::diff_cgroups(&old.etc(), &new_core.etc())?;
        println!();
        kernel_modules::diff_kernel_modules(&old.etc(), &new_core.etc())?;
        println!();
        flatpak::diff_flatpak(&old.etc(), &new_core.etc())?;
        println!();
        secrets::diff_secrets(&old.etc(), &new_core.etc())?;
        println!();
        s6::diff_system_s6(&old.etc(), &new_core.etc())?;
        s6::render_plan(&s6::plan_system(Some(old), booted.as_ref(), new_core));
        println!();
        s6::diff_user_s6(&old.etc(), &new_core.etc())?;
        println!();
        state::diff_state_directories(&old.etc(), &new_core.etc())?;
        println!();
    } else {
        println!("(No current-system found. Initial deployment)");
    }

    if let Some(msg) = reboot_labels(&boot_changes(new_core)) {
        println!("{}", format!("⚠️  NOTICE: {}", msg).bold().yellow());
        println!(
            "{}",
            "   A reboot is required for these changes to fully take effect.\n".yellow()
        );
    }

    Ok(())
}
