use super::{PROFILE, install_bootloader, run};
use anyhow::{Context, Result, bail};
use std::fs;
use std::path::Path;
use std::process::Command;

/// `nix-env --delete-generations` に渡す世代指定を検証し、引数トークンへ分割する。
///
/// 許可する形式:
/// - `old` (現在の世代以外をすべて削除)
/// - `+<number>` (最新 N 世代を維持。例: `+5`)
/// - `<number>d` (N 日より古い世代を削除。例: `30d`)
/// - `<number>...` (スペース区切りの世代番号リスト。例: `12 13`)
fn parse_generations(spec: &str) -> Result<Vec<&str>> {
    let tokens: Vec<&str> = spec.split_whitespace().collect();
    if tokens.is_empty() {
        bail!("invalid generations specification: '{}'", spec);
    }

    let is_digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());

    let valid = match tokens.as_slice() {
        ["old"] => true,
        [single] => {
            if let Some(rest) = single.strip_prefix('+') {
                is_digits(rest)
            } else if let Some(rest) = single.strip_suffix('d') {
                is_digits(rest)
            } else {
                is_digits(single)
            }
        }
        many => many.iter().all(|t| is_digits(t)),
    };

    if !valid {
        bail!("invalid generations specification: '{}'", spec);
    }

    Ok(tokens)
}

pub(super) fn gc(generations: &str, keep_direnv: bool) -> Result<()> {
    println!("==================================================");
    println!(" [neet] Cleaning up old system generations");
    println!("==================================================");

    let tokens = parse_generations(generations)?;

    // 1. 指定世代の削除（"12 13" は複数引数として nix-env に渡す）
    println!(
        "==> [neet] Removing system profile generation(s): {}...",
        tokens.join(" ")
    );
    let mut c = Command::new("nix-env");
    c.args(["-p", PROFILE, "--delete-generations"])
        .args(&tokens);
    run(c).context("failed to delete system profile generations")?;

    // 2. 壊れた自動 GC ルートのクリーンアップ
    let _ = Command::new("find")
        .args(["/nix/var/nix/gcroots/auto/", "-xtype", "l", "-delete"])
        .status();

    if !keep_direnv {
        println!("==> [neet] Purging active direnv gcroots...");
        // リンク先が .direnv を含む auto gcroots を明示的に削除
        purge_direnv_gcroots();
    } else {
        println!("==> [neet] Preserving nix-direnv environments (gcroots kept intact).");
    }

    // 3. Nix Store のガベージコレクション
    println!("==> [neet] Collecting garbage from Nix Store...");
    let mut c = Command::new("nix-store");
    c.arg("--gc");
    run(c).context("nix-store --gc failed")?;

    // 4. ブートローダー環境の同期
    println!("==> [neet] Synchronizing bootloader environment...");
    install_bootloader(Path::new(PROFILE))?;

    println!("==================================================");
    println!(" [neet] System cleanup completed successfully!");
    println!("==================================================");
    Ok(())
}

/// リンク先に ".direnv" を含む自動 GC ルートを検索して削除する
fn purge_direnv_gcroots() {
    let auto_roots = Path::new("/nix/var/nix/gcroots/auto");
    if let Ok(entries) = fs::read_dir(auto_roots) {
        for entry in entries.flatten() {
            if let Ok(target) = fs::read_link(entry.path()) {
                if target.to_string_lossy().contains(".direnv") {
                    let _ = fs::remove_file(entry.path());
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::parse_generations;

    #[test]
    fn accepts_valid_specs() {
        assert_eq!(parse_generations("+5").unwrap(), vec!["+5"]);
        assert_eq!(parse_generations("30d").unwrap(), vec!["30d"]);
        assert_eq!(parse_generations("old").unwrap(), vec!["old"]);
        assert_eq!(parse_generations("12").unwrap(), vec!["12"]);
        assert_eq!(parse_generations("12 13").unwrap(), vec!["12", "13"]);
        assert_eq!(parse_generations("  12   13  ").unwrap(), vec!["12", "13"]);
    }

    #[test]
    fn rejects_invalid_specs() {
        for bad in ["", "   ", "+", "d", "foo", "-d", "+5 30d", "old 12", "12a"] {
            assert!(parse_generations(bad).is_err(), "should reject {bad:?}");
        }
    }
}
