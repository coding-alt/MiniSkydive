#!/bin/bash
# Create/trust a stable local code-signing certificate so macOS keeps TCC
# permissions (screen recording, accessibility, microphone, speech) across rebuilds.
set -euo pipefail

NAME="${SKYDIVE_SIGN_ID:-Skydive-Agent Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$NAME\""; then
  echo "==> 已存在可用的固定签名证书：$NAME"
  exit 0
fi

echo "==> 创建本地固定签名证书：$NAME"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/miniskydive-cert.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
PASS="$(openssl rand -hex 16)"

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 \
  -subj "/CN=$NAME/O=MiniSkydive/C=CN" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

openssl pkcs12 -export -legacy \
  -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/identity.p12" -passout "pass:$PASS" -name "$NAME" 2>/dev/null

security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$NAME\""; then
  echo "[错误] 证书已导入，但系统仍未信任。请在「钥匙串访问」中打开该证书，" >&2
  echo "       将「代码签名」信任设置为「始终信任」后重试。" >&2
  exit 1
fi

echo "==> 完成：$NAME 已可用于本机固定签名"
