# Security policy

## Report privately

[Open a private GitHub security advisory](https://github.com/TKY-27/SwiftOffice/security/advisories/new). Please keep reports and reproductions out of public issues and pull requests until disclosure. Include the affected version or commit, platform, Swift or SDK version, steps to reproduce, expected behavior and impact. Use a minimal synthetic file and remove credentials, personal data and confidential content.

## Supported versions

Fixes target the latest stable release line (1.0.x and later). Older release lines and superseded prereleases receive no backports. Upgrade to the fixed release identified in the advisory.

## Response and disclosure

1. The maintainer aims to acknowledge a private report within **seven calendar days**. This is a response target, not a deadline for a fix.
2. The maintainer investigates privately, requests missing details and shares the assessment of impact, affected versions and available mitigations with the reporter.
3. For a confirmed vulnerability, the maintainer prepares a fix and regression check privately, coordinates a disclosure date with the reporter and requests a CVE through GitHub when appropriate. Urgent risks may require earlier mitigation guidance.
4. The maintainer publishes a [GitHub Security Advisory](https://github.com/TKY-27/SwiftOffice/security/advisories) with affected and fixed versions, impact, upgrade instructions and any workarounds. Reporter credit is optional. Release notes link to the advisory.

[Security](docs/SECURITY.md) covers isolation, sanitizing, signatures and encryption. [Compatibility](docs/COMPATIBILITY.md#limits) lists parser limits.
