# Security policy

## Supported versions

Only the latest App Store version and `main` get security fixes.

## Reporting a vulnerability

Please do **not** open a public issue. Use the repository's
[private vulnerability reporting](https://github.com/cinevia-app/cinevia-apple/security/advisories/new)
or e-mail **support@juergenkoller.software** (subject "Cinevia security"). Include the app version, device,
system version, steps to reproduce and the impact you see. We acknowledge within 7 days, agree on a fix
and a disclosure date with you, and credit you in the CHANGELOG unless you prefer otherwise.

Server issues: see the [server's security policy](https://github.com/cinevia-app/cinevia/blob/main/SECURITY.md).

## Security model of the app

- **Server connection:** TLS. On first contact the app pins the server's public key (SHA-256 of the SPKI)
  and refuses a different key afterwards. Pairing needs the six-digit code that only the server shows; the
  resulting token is kept in the Keychain.
- **Remote control (REST/MCP):** off by default on the Mac. Loopback `127.0.0.1:47811` and, when enabled,
  the local network on `47812` with TLS (self-signed, fingerprint shown in the settings). Every client needs
  a token from pairing with a PIN shown on screen; tokens have roles and can be revoked in the settings.
  Requests from outside the local network are refused.
- **No data collection:** no analytics, no crash reporting to third parties, no advertising identifiers.
  Diagnosis data is only shared when you press "share" yourself.
