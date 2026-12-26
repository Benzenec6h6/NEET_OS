use super::manifest::with_suffix;
use crate::user_group::{resolve_gid, resolve_uid};
use neet_core::atomic::{sync_parent, tmp_sibling};
use std::fs::{self, File, OpenOptions};
use std::io;
use std::os::unix::fs::{fchown, OpenOptionsExt, PermissionsExt};
use std::path::Path;

pub fn copy_managed_file(src: &Path, target: &Path, mode_str: &str) -> io::Result<()> {
    let mode = u32::from_str_radix(mode_str, 8).map_err(|_| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("invalid mode '{mode_str}'"),
        )
    })?;

    let uid_spec = fs::read_to_string(with_suffix(src, ".uid")).unwrap_or_else(|_| "+0".into());
    let gid_spec = fs::read_to_string(with_suffix(src, ".gid")).unwrap_or_else(|_| "+0".into());
    let uid = resolve_uid(uid_spec.trim());
    let gid = resolve_gid(gid_spec.trim());

    if uid.is_none() {
        eprintln!(
            "neet-activate: warning: could not resolve uid '{}' for '{}', defaulting to 0",
            uid_spec.trim(),
            target.display()
        );
    }
    if gid.is_none() {
        eprintln!(
            "neet-activate: warning: could not resolve gid '{}' for '{}', defaulting to 0",
            gid_spec.trim(),
            target.display()
        );
    }

    let tmp = tmp_sibling(target);
    let _ = fs::remove_file(&tmp);
    let res = (|| {
        let mut input = File::open(src)?;
        let mut out = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp)?;
        io::copy(&mut input, &mut out)?;
        fchown(&out, Some(uid.unwrap_or(0)), Some(gid.unwrap_or(0)))?;
        out.set_permissions(fs::Permissions::from_mode(mode & 0o7777))?;
        out.sync_all()?;
        drop(out);
        fs::rename(&tmp, target)
    })();

    if res.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    res?;
    sync_parent(target)
}
