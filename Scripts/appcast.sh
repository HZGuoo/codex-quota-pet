#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
version=$(tr -d '[:space:]' < VERSION)
file="CodexQuotaPet-$version-macos-universal.zip"
key=$(plutil -extract SUPublicEDKey raw Resources/Info.plist)
: "${SPARKLE_PRIVATE_KEY:?Missing Sparkle signing key}"
signer=.build/Sparkle-2.11.0/bin/sign_update
attrs=$(print -rn -- "$SPARKLE_PRIVATE_KEY" | "$signer" --ed-key-file - "dist/$file")
unset SPARKLE_PRIVATE_KEY
signature=$(echo "$attrs" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
swift - "$key" "$signature" "dist/$file" <<'SWIFT'
import Foundation
import CryptoKit
let args = CommandLine.arguments
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: args[1])!)
let archive = try Data(contentsOf: URL(fileURLWithPath: args[3]))
guard let sig = Data(base64Encoded: args[2]), key.isValidSignature(sig, for: archive) else {
    fatalError("Archive signature does not match SUPublicEDKey")
}
SWIFT
cat > dist/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Codex Quota Pet</title>
<item>
<title>Codex Quota Pet $version</title>
<sparkle:version>$version</sparkle:version>
<sparkle:shortVersionString>$version</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
<enclosure url="https://github.com/HZGuoo/codex-quota-pet/releases/download/v$version/$file" $attrs type="application/octet-stream"/>
</item>
</channel></rss>
XML
xmllint --noout dist/appcast.xml
