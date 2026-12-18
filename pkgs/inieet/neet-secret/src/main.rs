mod decrypt;
mod manifest;
mod tpm;

use clap::{Parser, Subcommand};
use std::path::PathBuf;

#[derive(Parser)]
#[command(name = "neet-secret")]
#[command(about = "Secret management tool for NEET_OS")]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    Decrypt {
        #[arg(short, long, default_value = "/etc/secrets-manifest.json")]
        manifest: PathBuf,

        #[arg(short, long, default_value = "/var/lib/sshd/ssh_host_ed25519_key")]
        key: PathBuf,

        #[arg(long)]
        tpm: bool,

        #[arg(
            long,
            default_value_t = tpm::DEFAULT_AGE_NV_INDEX,
            value_parser = parse_hex_or_dec
        )]
        tpm_nv_index: u32,

        #[arg(long, default_value = tpm::DEFAULT_TPM_PUB_KEY)]
        tpm_pub_key: PathBuf,

        #[arg(short, long, default_value = "/run/secrets")]
        out_dir: PathBuf,
    },

    Print {
        file: PathBuf,

        #[arg(short, long)]
        key: Option<PathBuf>,

        #[arg(long)]
        tpm: bool,

        #[arg(
            long,
            default_value_t = tpm::DEFAULT_AGE_NV_INDEX,
            value_parser = parse_hex_or_dec
        )]
        tpm_nv_index: u32,

        #[arg(long, default_value = tpm::DEFAULT_TPM_PUB_KEY)]
        tpm_pub_key: PathBuf,
    },
}

/// 16進数 ("0x...") または 10進数の文字列を u32 にパースする
fn parse_hex_or_dec(s: &str) -> Result<u32, String> {
    if let Some(stripped) = s.strip_prefix("0x") {
        u32::from_str_radix(stripped, 16).map_err(|e| format!("Invalid hex index: {}", e))
    } else {
        s.parse::<u32>()
            .map_err(|e| format!("Invalid index: {}", e))
    }
}

fn main() -> anyhow::Result<()> {
    let cli = Cli::parse();

    match cli.command {
        Commands::Decrypt {
            manifest,
            key,
            tpm,
            tpm_nv_index,
            tpm_pub_key,
            out_dir,
        } => {
            if !manifest.exists() {
                println!("neet-secret: no secrets manifest found. Skipping.");
                return Ok(());
            }

            let identity = if tpm {
                tpm::load_tpm_identity(tpm_nv_index, &tpm_pub_key)?
            } else {
                decrypt::load_ssh_identity(&key)?
            };

            decrypt::run_decrypt(&manifest, identity.as_ref(), &out_dir)?;
        }

        Commands::Print {
            file,
            key,
            tpm,
            tpm_nv_index,
            tpm_pub_key, // ★
        } => {
            let identity = if tpm {
                tpm::load_tpm_identity(tpm_nv_index, &tpm_pub_key)?
            } else if let Some(key_path) = key {
                decrypt::load_ssh_identity(&key_path)?
            } else {
                anyhow::bail!("Either --tpm or --key must be specified for print");
            };

            decrypt::print_secret(&file, identity.as_ref())?;
        }
    }

    Ok(())
}
