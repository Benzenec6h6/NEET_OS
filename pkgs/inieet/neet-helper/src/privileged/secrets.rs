use super::run;
use anyhow::{Context, Result, bail};
use neet_core::manifest::Core;
use std::fs;
use std::path::Path;
use std::process::Command;

#[derive(Debug, serde::Deserialize)]
struct SecretsRuntime {
    binary: String,
    backend: String,
    identity_path: String,
    tpm_pub_key: String,
    out_dir: String,
}

impl SecretsRuntime {
    fn same_config(&self, other: &Self) -> bool {
        self.backend == other.backend
            && self.identity_path == other.identity_path
            && self.tpm_pub_key == other.tpm_pub_key
            && self.out_dir == other.out_dir
    }
}

fn read_secrets_runtime(etc: &Path) -> Result<Option<SecretsRuntime>> {
    let path = etc.join("secrets-runtime.json");
    if !path.exists() {
        return Ok(None);
    }
    let data =
        fs::read_to_string(&path).with_context(|| format!("failed to read {}", path.display()))?;
    let rt = serde_json::from_str(&data)
        .with_context(|| format!("failed to parse {}", path.display()))?;
    Ok(Some(rt))
}

pub(super) fn sync_secrets_on_switch(
    current: Option<&Core>,
    new: &Core,
    secret_diff: &crate::diff::secrets::SecretsDiff,
) -> Result<bool> {
    let Some(new_rt) = read_secrets_runtime(&new.etc())? else {
        return Ok(false);
    };
    let manifest_path = new.etc().join("secrets-manifest.json");
    if !manifest_path.exists() {
        return Ok(false);
    }

    let old_rt = current
        .map(|c| read_secrets_runtime(&c.etc()))
        .transpose()?
        .flatten();
    let runtime_changed = old_rt
        .as_ref()
        .map_or(true, |old| !old.same_config(&new_rt));

    if secret_diff.is_empty() && !runtime_changed {
        return Ok(false);
    }

    let mut cmd = Command::new(&new_rt.binary);
    cmd.arg("decrypt")
        .arg("--manifest")
        .arg(&manifest_path)
        .arg("--out-dir")
        .arg(&new_rt.out_dir);

    match new_rt.backend.as_str() {
        "tpm2" => {
            cmd.arg("--tpm")
                .arg("--tpm-pub-key")
                .arg(&new_rt.tpm_pub_key);
        }
        "ssh" => {
            if !Path::new(&new_rt.identity_path).exists() {
                bail!(
                    "SSH host key {} not found; skipping decryption",
                    new_rt.identity_path
                );
            }
            cmd.arg("--key").arg(&new_rt.identity_path);
        }
        other => bail!("unknown secrets backend: {other}"),
    }

    println!("==> [neet] Re-decrypting updated secrets...");
    run(cmd)?;
    Ok(true)
}
