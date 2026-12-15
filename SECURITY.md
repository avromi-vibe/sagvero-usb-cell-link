# Security

## Design boundary

The normal Windows app runs as the user. A separately installed LocalSystem service performs fixed adapter operations. Its executable and scripts belong under protected Program Files, with service session state under protected ProgramData.

The service accepts a narrow named-pipe START/STATUS/STOP protocol. Requests are tied to the actual pipe client process, user identity, and process lifetime. Required loopback listeners must belong to that process. The client cannot submit an arbitrary executable, script, command line, or privileged output path. Stop/reconnect ownership checks prevent another session from being adopted accidentally.

Do not weaken those protections to make installation easier. Never configure the privileged service to execute user-writable copies of the runtime. Phone debugging authorization, packet validation, certificate verification, and third-party binary verification are part of the boundary.

## Reporting

If this GitHub repository enables private vulnerability reporting, use its **Security → Advisories → Report a vulnerability** option. Otherwise ask the maintainer for a private reporting channel before disclosing exploit details. No private reporting email address has been designated.

For ordinary bugs, provide minimal redacted logs and reproduction steps. Do not upload debugging identities, Android keystores, certificate private keys, credentials, device serial numbers, account-page captures, or access-bearing URLs.

## Scope and status

This is actively developed software with known device and network limitations. A source check or local relay test is not a security audit. Support policy and release channels will be defined when publication is approved.
