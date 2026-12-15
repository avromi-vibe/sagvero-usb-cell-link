# Third-party notices

The project's MIT license applies to project-owned source code. It does not replace any upstream license.

| Component | Version used | Source and license |
| --- | --- | --- |
| tun2socks | 2.6.0 | [Official source](https://github.com/xjasonlyu/tun2socks/tree/v2.6.0); MIT license, copyright Jason Lyu. Preserve its license and applicable dependency notices when redistributing a build. |
| Wintun prebuilt DLL | 0.14.1 | [Official distribution](https://www.wintun.net/); the signed DLL has a separate **Prebuilt Binaries License** supplied by WireGuard LLC. It is not relicensed under this project's MIT license. |
| Android SDK/build tools | Platform 35 / Build Tools 35.0.0 | Downloaded as build inputs from Google's official repository; retain and follow the applicable upstream terms. SDK files are not part of this source snapshot. |

`adapter/Stage-Assets.ps1` downloads pinned upstream adapter assets, verifies hashes, validates the Wintun signature, and stages the accompanying license files. A Windows installer built from staged binaries must preserve those notices. The source repository is intended to exclude staged executables and DLLs.

The Wintun binary license contains restrictions and a conditional distribution exception for software using its permitted API. Consult the complete license supplied with the exact download before distributing binaries; this notice is not a substitute for it. Upstream Wintun source and prebuilt DLL licensing are not interchangeable.

Sagvero logo files, the Sagvero name, and other brand materials are excluded from the source-code license. Branding rights are reserved; see [assets/NOTICE.md](assets/NOTICE.md).
