use anyhow::{anyhow, Context, Result};
use base64::Engine;
use rsa::pkcs8::DecodePublicKey;
use rsa::traits::PublicKeyParts;
use rsa::RsaPublicKey;
use serde::Deserialize;
use std::fs;
use std::path::{Path, PathBuf};
use std::str::FromStr;

use tss_esapi::{
    attributes::ObjectAttributesBuilder,
    constants::SessionType,
    handles::{NvIndexHandle, NvIndexTpmHandle, SessionHandle, TpmHandle},
    interface_types::{
        algorithm::HashingAlgorithm,
        key_bits::RsaKeyBits,
        resource_handles::{Hierarchy, NvAuth},
        session_handles::PolicySession,
    },
    structures::{
        Digest, MaxBuffer, Nonce, PcrSelectionListBuilder, PcrSlot, PublicKeyRsa,
        PublicRsaParametersBuilder, RsaExponent, RsaScheme, RsaSignature, Signature,
        SymmetricDefinition,
    },
    Context as TssContext, TctiNameConf,
};

pub const DEFAULT_AGE_NV_INDEX: u32 = 0x01500000;
pub const DEFAULT_TPM_PUB_KEY: &str = "/var/lib/sbctl/keys/tpm-pcr.pub.pem";

#[derive(Deserialize, Debug)]
struct MeasureOutput {
    sha256: Option<Vec<MeasureEntry>>,
}

#[derive(Deserialize, Debug)]
struct MeasureEntry {
    pcrs: Vec<u32>,
    pol: String,
    sig: String,
}

/// TPM 2.0 NVRAM から age 秘密鍵を安全に読み出し、age::Identity を復元する (完全静的実装)
pub fn load_tpm_identity(nv_index_raw: u32, pub_key_path: &Path) -> Result<Box<dyn age::Identity>> {
    let tcti = TctiNameConf::from_str("device:/dev/tpmrm0")
        .context("Failed to configure TCTI for /dev/tpmrm0")?;
    let mut ctx = TssContext::new(tcti).context("Failed to connect to TPM 2.0 device")?;

    // 1. ESP (/boot/EFI/Linux/) 内の *.pcr.json を走査して署名ファイルを見つける
    let (pol_hex, sig_b64) = find_pcr_signature(&mut ctx)?;
    let pol_bytes = hex::decode(&pol_hex).context("Failed to decode policy digest hex")?;
    let sig_bytes = base64::engine::general_purpose::STANDARD
        .decode(&sig_b64)
        .context("Failed to decode signature base64")?;

    // 2. Pure Rust で tpm-pcr.pub.pem を読み込み、RSA 2048 公開鍵 (Modulus) を抽出
    let pem_str = fs::read_to_string(pub_key_path)
        .with_context(|| format!("Failed to read TPM public key: {}", pub_key_path.display()))?;
    let rsa = RsaPublicKey::from_public_key_pem(&pem_str)
        .context("Failed to parse RSA public key PEM")?;
    let modulus = rsa.n().to_bytes_be();

    // 3. tss-esapi で TPM に外部公開鍵をロード
    let pub_key_rsa = PublicKeyRsa::try_from(modulus)
        .map_err(|e| anyhow!("Invalid RSA modulus size for TPM: {:?}", e))?;

    let rsa_params = PublicRsaParametersBuilder::new()
        .with_scheme(RsaScheme::Null)
        .with_key_bits(RsaKeyBits::Rsa2048)
        .with_exponent(RsaExponent::create(65537)?)
        .build()
        .map_err(|e| anyhow!("Failed to build PublicRsaParameters: {:?}", e))?;

    let obj_attrs = ObjectAttributesBuilder::new()
        .with_decrypt(true)
        .with_sign_encrypt(true)
        .with_user_with_auth(true)
        .build()
        .map_err(|e| anyhow!("Failed to build ObjectAttributes: {:?}", e))?;

    let tpm_public = tss_esapi::structures::PublicBuilder::new()
        .with_public_algorithm(tss_esapi::interface_types::algorithm::PublicAlgorithm::Rsa)
        .with_name_hashing_algorithm(HashingAlgorithm::Sha256)
        .with_object_attributes(obj_attrs)
        .with_rsa_parameters(rsa_params)
        .with_rsa_unique_identifier(pub_key_rsa)
        .build()
        .map_err(|e| anyhow!("Failed to build TPM Public structure: {:?}", e))?;

    let signing_key_handle = ctx
        .load_external_public(tpm_public, Hierarchy::Owner)
        .context("Failed to load external public key into TPM")?;

    // 4. TPM 内部で署名を検証して VerifiedTicket を取得
    let approved_policy = Digest::try_from(pol_bytes.as_slice())
        .map_err(|e| anyhow!("Invalid policy digest size: {:?}", e))?;

    let pol_buffer = MaxBuffer::try_from(pol_bytes.clone())
        .map_err(|e| anyhow!("Invalid policy digest buffer: {:?}", e))?;
    let (a_hash, _) = ctx
        .hash(pol_buffer, HashingAlgorithm::Sha256, Hierarchy::Null)
        .context("Failed to compute SHA-256 hash of policy digest")?;

    let tpm_sig_data = PublicKeyRsa::try_from(sig_bytes)
        .map_err(|e| anyhow!("Invalid signature size: {:?}", e))?;

    let rsa_sig = RsaSignature::create(HashingAlgorithm::Sha256, tpm_sig_data)
        .map_err(|e| anyhow!("Failed to create RsaSignature: {:?}", e))?;
    let signature = Signature::RsaSsa(rsa_sig);

    let ticket = ctx
        .verify_signature(signing_key_handle, a_hash, signature)
        .context("TPM verify_signature failed: UKI measurement signature is invalid")?;

    let key_name = ctx
        .tr_get_name(signing_key_handle.into())
        .context("Failed to get TPM key name for signing key")?;
    println!("neet-secret: key_name = {}", hex::encode(key_name.value()));

    // 5. ポリシーセッションを開始
    let session = ctx
        .start_auth_session(
            None,
            None,
            None,
            SessionType::Policy,
            SymmetricDefinition::AES_256_CFB,
            HashingAlgorithm::Sha256,
        )
        .context("Failed to start TPM policy session")?
        .ok_or_else(|| anyhow!("Expected auth session handle"))?;

    let policy_session = PolicySession::try_from(session)
        .context("Failed to convert AuthSession to PolicySession")?;

    // (a) 現在の PCR 11 を測定
    let pcr11_selection = PcrSelectionListBuilder::new()
        .with_selection(HashingAlgorithm::Sha256, &[PcrSlot::Slot11])
        .build()
        .context("Failed to build PCR 11 selection")?;

    ctx.policy_pcr(policy_session, Digest::default(), pcr11_selection)
        .context("policy_pcr (11) failed: PCR 11 measurement does not match approved policy")?;

    // (b) PolicyAuthorize を実行 (チケット + 公認鍵名で承認)
    ctx.policy_authorize(
        policy_session,
        approved_policy,
        Nonce::default(),
        &key_name,
        ticket,
    )
    .context("policy_authorize failed: policy was not authorized by tpm-pcr key")?;

    // (c) セキュアブート状態 (PCR 7) を測定
    let pcr7_selection = PcrSelectionListBuilder::new()
        .with_selection(HashingAlgorithm::Sha256, &[PcrSlot::Slot7])
        .build()
        .context("Failed to build PCR 7 selection")?;

    ctx.policy_pcr(policy_session, Digest::default(), pcr7_selection)
        .context("policy_pcr (7) failed: Secure Boot state mismatch")?;

    // 6. ポリシーを満たしたセッションで NVRAM 読み取り
    let nv_tpm_handle = NvIndexTpmHandle::new(nv_index_raw)
        .map_err(|e| anyhow!("Invalid NV index 0x{:08x}: {:?}", nv_index_raw, e))?;
    let esys_handle = ctx
        .tr_from_tpm_public(TpmHandle::NvIndex(nv_tpm_handle))
        .context("Failed to retrieve ESYS handle for NV index from TPM")?;
    let nv_handle = NvIndexHandle::from(esys_handle);

    ctx.set_sessions((Some(session), None, None));
    let raw_data = ctx
        .nv_read(NvAuth::NvIndex(nv_handle), nv_handle, 128, 0)
        .context("Failed to read age secret key from TPM NVRAM")?;

    // 7. age 秘密鍵をパースして復元
    let prefix = b"AGE-SECRET-KEY-1";
    let start_pos = raw_data
        .windows(prefix.len())
        .position(|w| w == prefix)
        .ok_or_else(|| {
            anyhow!(
                "AGE-SECRET-KEY-1 not found in TPM NVRAM buffer (raw: {:02x?})",
                raw_data.as_slice()
            )
        })?;

    let candidate = &raw_data[start_pos..];
    let valid_len = candidate
        .iter()
        .position(|&b| !b.is_ascii_alphanumeric() && b != b'-')
        .unwrap_or(candidate.len());

    let key_str = std::str::from_utf8(&candidate[..valid_len])
        .context("TPM NVRAM data is not valid UTF-8 string")?
        .trim();

    let identity = age::x25519::Identity::from_str(key_str).map_err(|e| {
        anyhow!(
            "Failed to parse age secret key from TPM (key_str: '{}'): {}",
            key_str,
            e
        )
    })?;

    println!(
        "neet-secret: successfully unlocked TPM secret store via UKI PolicyAuthorize (static TSS2)"
    );
    Ok(Box::new(identity))
}

/// ESP 上の *.pcr.json を走査して現在の UKI に対応する (pol, sig) を特定
fn find_pcr_signature(ctx: &mut TssContext) -> Result<(String, String)> {
    let pcr11_selection = PcrSelectionListBuilder::new()
        .with_selection(HashingAlgorithm::Sha256, &[PcrSlot::Slot11])
        .build()
        .context("Failed to build PCR selection")?;

    // ★ 戻り値は 3 要素のタプル: (_counter, _selected_pcrs, digest_list)
    let (_, _, digest_list) = ctx
        .pcr_read(pcr11_selection.clone())
        .context("Failed to read hardware PCR 11")?;

    let current_pcr11_digest = digest_list
        .value()
        .first()
        .ok_or_else(|| anyhow!("PCR 11 value not returned by TPM"))?;
    let current_pcr11_hex = hex::encode(current_pcr11_digest.value());
    println!("neet-secret: current hardware PCR 11 = {current_pcr11_hex}");

    // ★ 現在の PCR 11 から期待される PolicyPCR(11) ダイジェストを Trial セッションで算出
    let trial_session = ctx
        .start_auth_session(
            None,
            None,
            None,
            SessionType::Trial,
            SymmetricDefinition::AES_256_CFB,
            HashingAlgorithm::Sha256,
        )
        .context("Failed to start TPM trial session")?
        .ok_or_else(|| anyhow!("Expected trial session handle"))?;

    let trial_policy = PolicySession::try_from(trial_session)
        .context("Failed to convert trial session to PolicySession")?;

    ctx.policy_pcr(trial_policy, Digest::default(), pcr11_selection)
        .context("Failed to compute trial policy_pcr (11)")?;

    let expected_pol_digest = ctx
        .policy_get_digest(trial_policy)
        .context("Failed to get trial policy digest")?;
    let expected_pol_hex = hex::encode(expected_pol_digest.value());
    let _ = ctx.flush_context(SessionHandle::from(trial_session).into());

    let search_dirs = [
        PathBuf::from("/boot/EFI/Linux"),
        PathBuf::from("/efi/EFI/Linux"),
    ];

    for dir in &search_dirs {
        if !dir.exists() {
            continue;
        }

        let entries = fs::read_dir(dir).context("failed to read EFI/Linux directory")?;
        for entry in entries.filter_map(Result::ok) {
            let path = entry.path();
            if path
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .ends_with(".pcr.json")
            {
                if let Ok(content) = fs::read_to_string(&path) {
                    if let Ok(parsed) = serde_json::from_str::<MeasureOutput>(&content) {
                        if let Some(list) = parsed.sha256 {
                            for item in list {
                                if item.pcrs.contains(&11)
                                    && item.pol.eq_ignore_ascii_case(&expected_pol_hex)
                                {
                                    return Ok((item.pol, item.sig));
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Err(anyhow!(
        "No matching PCR signature file (*.pcr.json) found on ESP for current UKI (PCR 11: {})",
        current_pcr11_hex
    ))
}
