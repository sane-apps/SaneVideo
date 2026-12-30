This folder is for SaneVideo's Setapp build.

SaneVideo ships three ways: the direct download (bundle ID `com.sanevideo.app`,
Sparkle updates, optional Donate), the Mac App Store (`SaneVideoAppStore`
target) and Setapp. The Setapp build is its own target, `SaneVideoSetapp`, with
the `SaneVideoSetapp` scheme and the `Release-Setapp` configuration. It:

- uses bundle ID `com.sanevideo.app-setapp` (permanent once Setapp has it).
  SaneVideo embeds no extensions or helper tools; any added later would use
  `com.sanevideo.app-setapp.<suffix>`;
- compiles with the `SETAPP` flag and links the Setapp framework (Swift
  Package, 5.6.0). The direct and App Store targets never link it;
- links no Sparkle and shows no update, licence, Donate, Sponsor or price
  wording, and never calls itself free: Setapp handles payment;
- blocks SaneUI's anonymous usage pings and any licence or update request in
  the app (`SetappNetworkPolicy`), because the app asks no consent for them;
- is Apple silicon only (`MPSupportedArchitectures` = arm64), like every
  SaneVideo build, and needs macOS 26 (`LSMinimumSystemVersion`);
- reports a Setapp usage event when a recording starts or stops and when an
  export or share starts, and lets Setapp show release notes after an update.

Files here:

- `setappPublicKey.pem`: Setapp's public key for SaneVideo (4096-bit RSA,
  sha256 `3ce2a761…29bc`, issued 17 Dec 2026 when the app slot was created; a
  public key, safe to publish). The Setapp target copies it into the app's
  Resources so the Setapp framework can check the membership. If this file
  ever holds the `SETAPP-PUBLIC-KEY-PLACEHOLDER` marker or no valid key,
  `setapp_package` and `setapp_upload` refuse to run.

Unsigned compile check (no key needed; output is not uploadable):

```bash
./scripts/SaneMaster.rb setapp_package --project "$(pwd)" --app-name SaneVideo --scheme SaneVideoSetapp --compile-check
```

Build, sign, notarize and check the archive (maintainer only; needs the real
key and the Developer ID key):

```bash
./scripts/SaneMaster.rb setapp_package --project "$(pwd)" --app-name SaneVideo --scheme SaneVideoSetapp --version 1.1.1
```

Setapp's reviewers asked that every submission explain each capability its upload
check flags. Check `review-capabilities.txt` against the build, then put it in the
file given to `setapp_upload --review-comments-file` (2,000 characters at most).

Setapp release notes are public customer copy. Keep review-team context in
the private review comments. Never submit for review or release without the
owner's say-so.
