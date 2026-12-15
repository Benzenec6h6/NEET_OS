//! neet-activate
//!
//! System initialization binary for Nix-based environments.

mod bin_setup;
mod etc_syncer;
mod firmware_setup;
mod fs_setup;
mod modules_setup;
mod net_setup;
mod s6_setup;
mod shutdown;
mod user_group;
mod wrappers;

use neet_core::atomic::atomic_symlink;
use neet_core::manifest::Core;
use std::env;
use std::io;
use std::path::Path;

fn main() {
    let args: Vec<String> = env::args().collect();

    let prog_name = Path::new(&args[0])
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("");

    // 1. "poweroff" や "reboot" という名前で直接叩かれた場合の分岐
    match prog_name {
        "poweroff" => {
            let _ = shutdown::do_shutdown(shutdown::Action::Poweroff);
            std::process::exit(0);
        }
        "reboot" => {
            let _ = shutdown::do_shutdown(shutdown::Action::Reboot);
            std::process::exit(0);
        }
        _ => {}
    }

    let subcommand = args.get(1).map(|s| s.as_str());
    match subcommand {
        Some("poweroff") => {
            let _ = shutdown::do_shutdown(shutdown::Action::Poweroff);
        }
        Some("reboot") => {
            let _ = shutdown::do_shutdown(shutdown::Action::Reboot);
        }
        Some("switch") => {
            let Some(core_arg) = args.get(2) else {
                eprintln!("usage: neet-activate switch <core> [--keep-booted-kernel-bound]");
                std::process::exit(1);
            };

            // フラグの検出
            let keep_kernel_bound = args.iter().any(|a| a == "--keep-booted-kernel-bound");

            let result =
                Core::load(Path::new(core_arg)).and_then(|c| run_switch(&c, keep_kernel_bound));
            if let Err(e) = result {
                eprintln!("neet-activate: switch failed: {e}");
                std::process::exit(1);
            }
        }

        // それ以外（通常ブート時）
        _ => {
            let Some(core_arg) = args.get(1) else {
                eprintln!("usage: neet-activate <core>\n   or: neet-activate switch <core>");
                std::process::exit(1);
            };
            let result = Core::load(Path::new(core_arg)).and_then(|c| run(&c));
            if let Err(e) = result {
                eprintln!("neet-activate: fatal: {e}");
                std::process::exit(1);
            }
        }
    }
}

/// 稼働中の動的切り替え（rebuild switch 用）
fn run_switch(core: &Core, keep_kernel_bound: bool) -> io::Result<()> {
    core.validate()?;
    let old = Core::load(Path::new("/run/current-system")).ok();
    println!("neet-activate: [switch] updating system configuration...");

    // 1. 新しい世代の /etc を同期 (/etc/state-directories.json もここで実体化)
    println!("neet-activate: [switch] syncing /etc...");
    etc_syncer::setup_etc(&core.etc(), &[])?;

    // 2. /run/current-system を新しい core に張り替える
    atomic_symlink(&core.path, Path::new("/run/current-system"))?;
    if let Err(e) = fs_setup::setup_cgroup_plan() {
        eprintln!("neet-activate: [switch] warning: failed to apply cgroup plan: {e}");
    }

    // ★ 3. 宣言されたディレクトリ群を一括適用（新ユーザーの /home や新サービスの /var/lib/* など）
    fs_setup::setup_state_directories()?;
    fs_setup::setup_state_files()?;

    // 4. 基本ディレクトリの互換リンクやアカウンティングファイルを維持
    fs_setup::setup_base_directories()?;

    // 5. 新しい wrappers.json に基づいてラッパーバイナリを再生成
    if let Err(e) = wrappers::setup_wrappers() {
        eprintln!("neet-activate: [switch] warning: failed to setup wrappers: {e}");
    }

    // 6. /bin 配下のリンクを新しい世代に更新
    bin_setup::setup_bin(&core.system_path())?;

    // 7. カーネル依存リンク（modules / firmware）の安全な制御
    if keep_kernel_bound {
        println!(
            "neet-activate: [switch] kernel update pending reboot; preserving running /lib/modules and firmware"
        );
    } else {
        // カーネルが変わっていない、または force 時は安全に最新モジュールとファームウェアに切り替える
        modules_setup::setup_kernel_modules(&core.modules())?;
        firmware_setup::setup_firmware(&core.firmware())?;
    }

    // 8. ユーザー s6-rc の更新と稼働中セッションのリロード
    if let Err(e) = s6_setup::setup_user_s6(true, old.as_ref(), core) {
        eprintln!("neet-activate: [switch] warning: failed to update user s6: {e}");
    }

    println!("neet-activate: [switch] core system updated successfully.");
    Ok(())
}

/// 起動時初期化（変更なし）
fn run(core: &Core) -> io::Result<()> {
    core.validate()?;

    // 1. /etc の同期を最優先 (/etc/state-directories.json を配置)
    etc_syncer::setup_etc(&core.etc(), &[])?;

    // 2. 次にマウントを実行 (/run や /tmp を準備する)
    let plan_path = Path::new("/etc/mount-plan.json");
    fs_setup::setup_filesystems(plan_path)?;

    // /run がマウントされた直後に世代リンクを作る
    atomic_symlink(&core.path, Path::new("/run/current-system"))?;
    atomic_symlink(&core.path, Path::new("/run/booted-system"))?;

    // ★ 3. マウントされたファイルシステム上に、宣言された全ディレクトリを一括生成・権限設定
    fs_setup::setup_state_directories()?;
    fs_setup::setup_state_files()?;

    // 4. /var や /run 関連の互換シンボリックリンク等を整える
    fs_setup::setup_base_directories()?;

    // 5. Wrapper を作成
    if let Err(e) = wrappers::setup_wrappers() {
        eprintln!("neet-activate: warning: failed to setup wrappers: {e}");
    }

    // 6. その他の初期化
    bin_setup::setup_bin(&core.system_path())?;
    modules_setup::setup_kernel_modules(&core.modules())?;
    let _ = modules_setup::load_configured_modules();
    firmware_setup::setup_firmware(&core.firmware())?;
    net_setup::setup_existing_network()?;

    // ユーザー s6-rc DB を /var/lib に事前配置
    if let Err(e) = s6_setup::setup_user_s6(false, None, core) {
        eprintln!("neet-activate: warning: failed to setup user s6: {e}");
    }

    Ok(())
}
