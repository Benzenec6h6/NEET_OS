#!/usr/bin/env bash
set -euo pipefail

# カーネルのリソースマネージャを直接指定
export TPM2TOOLS_TCTI="device:/dev/tpmrm0"

NV_INDEX="0x01500000"
PCR_LIST="sha256:7"
TPM_PUB_KEY="/var/lib/sbctl/keys/tpm-pcr.pub.pem"

if [ "$(id -u)" -ne 0 ]; then
    echo "neet-tpm-enroll: error: root privileges are required (run with sudo or doas)." >&2
    exit 1
fi

if [ ! -f "$TPM_PUB_KEY" ]; then
    echo "neet-tpm-enroll: error: TPM policy public key not found at $TPM_PUB_KEY" >&2
    echo "Please generate the key pair first (step 1)." >&2
    exit 1
fi

echo "==> NEET OS: Initializing TPM 2.0 secret store with PolicyAuthorize..."

TMP_DIR=$(mktemp -d -t tpm-enroll.XXXXXX)
mount -t tmpfs none "$TMP_DIR"

cleanup() {
    # 一時セッションが残っていればフラッシュ
    if [ -f "$TMP_DIR/session.ctx" ]; then
        tpm2_flushcontext "$TMP_DIR/session.ctx" 2>/dev/null || true
    fi
    umount "$TMP_DIR" 2>/dev/null || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# 1. 公開鍵を TPM 形式としてロードして「鍵の名前 (Key Name)」を抽出
tpm2_loadexternal -C o -G rsa -u "$TPM_PUB_KEY" -c "$TMP_DIR/signing_key.ctx" -n "$TMP_DIR/signing_key.name"

# 2. Trial セッションを開始
tpm2_startauthsession -S "$TMP_DIR/session.ctx"

# (a) 先に PolicyAuthorize (tpm-pcr.pub による UKI 承認枠) を配置
tpm2_policyauthorize -S "$TMP_DIR/session.ctx" -n "$TMP_DIR/signing_key.name"

# (b) その後に PolicyPCR(7) を連結
tpm2_policypcr -S "$TMP_DIR/session.ctx" -l "$PCR_LIST" -L "$TMP_DIR/pcr.policy"

tpm2_flushcontext "$TMP_DIR/session.ctx"
rm -f "$TMP_DIR/session.ctx"

# 3. 既存スロットがあれば解放
tpm2_nvundefine "$NV_INDEX" -C o 2>/dev/null || true

# 4. NVRAM スロットを定義 (128 バイト, 複合ポリシー制限)
tpm2_nvdefine "$NV_INDEX" \
    -C o \
    -s 128 \
    -a "ownerread|policyread|ownerwrite" \
    -L "$TMP_DIR/pcr.policy"

# 5. age 鍵ペアを生成して NVRAM に書き込み
KEY_OUTPUT=$(age-keygen 2>&1)
PUB_KEY=$(echo "$KEY_OUTPUT" | grep -o 'age1[0-9a-z]\+' | head -n 1)

echo "$KEY_OUTPUT" | grep '^AGE-SECRET-KEY-' | tr -d '\r\n' | tpm2_nvwrite "$NV_INDEX" -C o -i -
unset KEY_OUTPUT

echo ""
echo "==> SUCCESS: Master age identity has been sealed into TPM2 NVRAM (authorized by $TPM_PUB_KEY)."
echo "Add the following public key to 'neet.security.secrets.editor.publicKeys':"
echo ""
echo "  \"$PUB_KEY\""
echo ""
