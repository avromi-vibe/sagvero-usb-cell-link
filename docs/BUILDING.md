# Building

Run commands from the repository root. A source check does not require elevation; installing and activating the Windows adapter does.

## Windows

Use Windows x64 with Windows PowerShell 5.1 and the .NET Framework compiler. The runtime uses Windows-specific WinUSB, named-pipe, shell, service, and network APIs. PowerShell 7 is not a replacement for the application's Windows PowerShell host.

`scripts/Check-Source.ps1` parses and compiles the Windows runtime without installing a service or changing routes. The scripts in `tools/` provide targeted tests. Some tests open local sockets or create temporary shortcuts/windows; review each test before running it. They do not establish live phone or carrier compatibility.

Before building an installer:

1. Build the Android Internet Sharing APK as described below.
2. Run `adapter/Stage-Assets.ps1` to download and verify the official Wintun and tun2socks dependencies. If the upstream release API does not expose a SHA-256 digest, the script requires `-TunArchiveSha256` with a separately verified publisher archive hash. Do not bypass its verification.
3. Run `scripts/Build-Windows.ps1`. Generated intermediate files belong in `work/`; the Windows installer is written to `dist/`.

The installer places executable service code under the protected Program Files directory and service state under ProgramData. Do not replace that layout with a privileged service that runs scripts from a user-writable folder.

## Android

Install a JDK and make it discoverable through `-JavaHome`, `JAVA_HOME`, or `javac` on PATH. The Android build currently uses SDK platform 35 and Build Tools 35.0.0. `tools/get_android_tools.py` downloads the official inputs into the local work directory. `-SdkPath` can select another SDK; otherwise the build uses `ANDROID_HOME` or `work/android-sdk`.

```powershell
python tools/get_android_tools.py
powershell -NoProfile -ExecutionPolicy Bypass -File tools/build.ps1 -InternetSharing
```

The APK package is `app.usbcell.link.sharing`. Build output, SDK downloads, generated dex/class files, and signing material are local artifacts and must not be committed.

The default Android build creates a local development key. To use a separately stored key, pass `-SigningKey` and `-SigningAlias` and set `USB_CELL_LINK_KEYSTORE_PASSWORD` in the build environment. Do not put that password in source, command history, or issue reports. `scripts/Build-Windows.ps1 -AndroidApk <path>` can select an externally built APK.

A locally generated development key is not the original application's private signing key. An APK signed with another key cannot update an already-installed APK with the same package name. Use an isolated test device/profile or plan the package/signing change before replacing an installation. Preserve your own signing key privately if you intend to maintain updates.

## Distribution

Prebuilt installer and APK downloads are available from [GitHub Releases](https://github.com/avromi-vibe/sagvero-usb-cell-link/releases). The Windows installer is currently unsigned. Builds are not claimed to be reproducible or independently audited. Test a built installer and APK together on the intended devices. Dependency notices must accompany redistributed components, and third-party binary terms remain separate from the project's source license.
