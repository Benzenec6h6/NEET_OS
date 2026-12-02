use anyhow::Result;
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
    let Ok(booted) = neet_core::manifest::booted() else {
        return Ok(Some(
            "Running system predates core manifest (reboot once to adopt it)".into(),
        ));
    };
    let (old, new) = (
        &booted.manifest.boot_components,
        &new_core.manifest.boot_components,
    );

    // 旧スキーマ(boot_components が空)なら一度再起動して移行
    if old.is_empty() {
        return Ok(Some(
            "Running system uses an older manifest schema (reboot once to adopt it)".into(),
        ));
    }

    let keys: BTreeSet<_> = old.keys().chain(new.keys()).collect();
    let reasons: BTreeSet<&str> = keys
        .into_iter()
        .filter(|k| old.get(*k) != new.get(*k))
        .map(|k| label(k))
        .collect();

    Ok((!reasons.is_empty()).then(|| reasons.into_iter().collect::<Vec<_>>().join(", ")))
}
