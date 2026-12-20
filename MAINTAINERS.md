# Maintainers

## Primary maintainer

- [HZGuoo](https://github.com/HZGuoo): product direction, protocol
  compatibility, security triage, pull-request review, and releases.

## Maintenance policy

- The primary maintainer reviews changes that affect authentication boundaries,
  proxy behavior, App Server protocol handling, exported data, or releases.
- External contributors may own focused issues after scope is agreed publicly.
- New maintainers will be listed here after sustained contributions and mutual
  agreement.
- Security reports follow `SECURITY.md`; public issues and pull requests follow
  the templates in `.github`.

This file documents current responsibility rather than implying a larger team.

## Sparkle releases

Use Scripts/build-app.sh for packaged builds. It downloads the pinned Sparkle
archive and checks its SHA-256. Plain SwiftPM builds retain manual checks.
Set the Actions secret `SPARKLE_PRIVATE_KEY` to the base64 Ed25519 seed matching
`SUPublicEDKey` before tagging. Keep a secure backup. Never commit or log the seed.
The workflow verifies the final ZIP signature before publishing appcast.xml.
Keep VERSION increasing and publish the feed with every latest release.
Verify the first upgrade using two consecutive packaged versions.
