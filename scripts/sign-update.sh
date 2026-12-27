#!/usr/bin/env bash
set -euo pipefail

# Zero-dependency Ed25519 keygen and release archive signer powered by Apple CryptoKit.
# Usage:
#   bash scripts/sign-update.sh keygen
#   bash scripts/sign-update.sh sign <private_key_base64> <path/to/WenBar-x.y.z.zip>

CMD="${1:-}"

if [ "$CMD" = "keygen" ]; then
  swift - <<'SWIFT'
import Foundation
import CryptoKit

let priv = Curve25519.Signing.PrivateKey()
let pubB64 = priv.publicKey.rawRepresentation.base64EncodedString()
let privB64 = priv.rawRepresentation.base64EncodedString()
print("SUPublicEDKey (put in WenBar/Info.plist):")
print(pubB64)
print("")
print("ED25519_PRIVATE_KEY (keep secret, e.g. GitHub Actions secret):")
print(privB64)
SWIFT
  exit 0
fi

if [ "$CMD" = "sign" ] && [ $# -ge 3 ]; then
  PRIV_KEY="$2"
  FILE_PATH="$3"
  SIG_OUT="${FILE_PATH}.sig"
  SIG="$(swift - "$PRIV_KEY" "$FILE_PATH" <<'SWIFT'
import Foundation
import CryptoKit

let args = CommandLine.arguments
guard args.count >= 3,
      let keyData = Data(base64Encoded: args[1].trimmingCharacters(in: .whitespacesAndNewlines)),
      let priv = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyData),
      let fileData = try? Data(contentsOf: URL(fileURLWithPath: args[2])) else {
    fputs("Invalid key or file\n", stderr)
    exit(1)
}
let sig = try priv.signature(for: fileData)
print(sig.base64EncodedString())
SWIFT
)"
  printf '%s\n' "$SIG" > "$SIG_OUT"
  echo "Signed: $SIG_OUT"
  echo "Release body annotation:"
  echo "ed25519($(basename "$FILE_PATH")): $SIG"
  exit 0
fi

echo "Usage:" >&2
echo "  bash scripts/sign-update.sh keygen" >&2
echo "  bash scripts/sign-update.sh sign <private_key_base64> <archive_path>" >&2
exit 1
