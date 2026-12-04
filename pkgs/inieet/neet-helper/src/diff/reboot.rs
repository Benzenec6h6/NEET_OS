use anyhow::{Context, Result};
use neet_core::manifest::Core;
use std::collections::BTreeSet;

fn label(key: &str) -> &'static str {
    match key {
        "kernel" | "modules" => "Kernel / Modules updated",
        "firmware" => "Hardware firmware updated",
        "kernelParams" => "Kernel command-line parameters changed",
        "microcode" => "CPU microcode updated",
        "stage1Plan" => "Stage 1 (initrd) mount plan changed",
        "stage2Plan" => "Filesystem / Storage mount plan changed",
        "modprobe" => "Modprobe configuration changed",
        _ => "Core boot configuration changed",
    }
}

pub fn check_reboot_required(new_core: &Core) -> Result<Option<String>> {
    let booted = neet_core::manifest::booted().context("booted system not found")?;

    let reasons: BTreeSet<&str> = new_core
        .manifest
        .boot_diff(&booted.manifest)
        .iter()
        .map(|k| label(k))
        .collect();

    Ok((!reasons.is_empty()).then(|| reasons.into_iter().collect::<Vec<_>>().join(", ")))
}
