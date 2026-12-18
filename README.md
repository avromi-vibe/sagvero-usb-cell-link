# Sagvero USB Cell Link

Android-to-Windows internet sharing over a USB cable, with installed apps on both devices.

Current source versions: **Windows 0.6.9** and **Android 0.6.1**. See [CHANGES.md](CHANGES.md) for the latest updates.

## Download and install

- [Download the Windows installer](https://github.com/avromi-vibe/sagvero-usb-cell-link/releases/download/v0.6.9/USB-Cell-Link-Setup.exe)
- [Download the Android app](https://github.com/avromi-vibe/sagvero-usb-cell-link/releases/download/v0.6.9/USB-Cell-Link-Internet.apk)
- [Release notes, installation steps, and checksums](https://github.com/avromi-vibe/sagvero-usb-cell-link/releases/tag/v0.6.9)

These are **preview builds**. The Windows installer is unsigned; known connection and streaming issues remain under investigation. Close the Windows app before updating, then follow the installation steps in the release notes.

## What it does

- Connects to an installed Android foreground service through the phone's USB debugging interface. The Windows client implements the debugging protocol itself; it does not launch `adb.exe` or an ADB server.
- Sends outbound IPv4 TCP, UDP unicast, and DNS traffic through a Windows virtual network adapter and the phone's cellular-bound sockets.
- Uses a protected Windows background service to activate the adapter. Installation and updates require administrator approval; normal Connect operations use the installed service.
- Provides connection diagnostics, periodic phone-internet checks, automatic reconnection after a previously working connection drops, and matching Sagvero window/shortcut identities.
- Uses a compact Sagvero interface with connection controls, setup help, and logos that open [sagvero.com](https://sagvero.com).

The application has no trial, software speed cap, or usage quota. Concurrency and idle-time safeguards protect resources. Carrier billing, hotspot classification, and whether a carrier can identify shared traffic are **not guaranteed**. Cellular-plan limits still apply.

## Requirements and current scope

Development and manual testing have focused on Windows 11 x64 and a Samsung Galaxy A16 running Android 16. The Android manifest permits Android 8 and later, but that is not a compatibility claim for every device.

You need mobile data, a data-capable USB cable, USB debugging enabled, and the phone's authorization for the Windows client. The phone app must be installed and its sharing service started. This is not Android's built-in USB tethering interface.

The Windows adapter currently routes IPv4. Existing IPv6 configuration is not changed. UDP support is outbound unicast request/reply; broadcast, multicast, and SOCKS UDP fragmentation are not implemented. QUIC can use the UDP relay, but compatibility and performance remain device- and network-dependent.

## Build from source

Prebuilt APKs and installers are attached to GitHub Releases. Generated binaries, downloaded dependencies, Android SDK files, and private signing keys are excluded from the source tree. See [BUILDING.md](docs/BUILDING.md) for prerequisites and build steps.

```powershell
# Parse and compile the Windows source without installing or connecting.
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/Check-Source.ps1

# Obtain the official Android build inputs, then build a locally signed APK.
python tools/get_android_tools.py
powershell -NoProfile -ExecutionPolicy Bypass -File tools/build.ps1 -InternetSharing

# Obtain verified adapter dependencies before building the Windows installer.
powershell -NoProfile -ExecutionPolicy Bypass -File adapter/Stage-Assets.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/Build-Windows.ps1
```

Run these commands from the repository root. Dependency staging downloads files but does not install or activate a network adapter. Read [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) before redistributing a built installer.

## Using an installed build

1. Install the Android APK, open USB Cell Link, and tap **Start sharing**.
2. Install the Windows companion and approve its background-service installation.
3. Connect the phone by USB, enable USB debugging, and approve phone authorization if asked.
4. Open **Sagvero USB Cell Link** on Windows and click **Connect**.

Keep the Windows window open. **Disconnect** and closing the window cancel automatic retries. A successful USB/adapter connection does not establish that every website is reachable: the background HTTPS check reports a single check's result. Mobile DNS failures, USB interruptions, filtering, or remote websites can still affect browsing.

## Troubleshooting and contributing

See [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) for diagnostics and known test limitations. When reporting an issue, include Windows/app/Android versions, the visible status, whether the window remained open, and approximate failure time. Remove private addresses, account information, device identifiers, and access-bearing links before sharing logs.

Do not commit local credentials, debugging identities, Android keystores, runtime records, or personal logs. See [SECURITY.md](SECURITY.md) for the service boundary and vulnerability-reporting guidance.

Project-owned source code is licensed under the [MIT license](LICENSE). Third-party components retain their own licenses. Sagvero names, logos, and artwork are excluded from the MIT grant; see [assets/NOTICE.md](assets/NOTICE.md).
