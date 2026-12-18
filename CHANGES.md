# Changes

## Windows 0.6.9 / Android 0.6.1

- Redesigned both interfaces with charcoal and champagne styling, clearer controls and icons, and compact setup instructions.
- Made the in-app Sagvero logos open https://sagvero.com, with keyboard/accessibility support and browser-unavailable fallbacks.
- Removed unnecessary marketing and implementation text from the main screens and shortened installer messages.
- Added idle cleanup for Windows UDP associations after 60 seconds without valid forwarded traffic. Active associations remain open.
- Added UDP rejection, idle-cleanup, and packet counters to connection diagnostics. The 32-association resource guard remains in place.
- Added local UDP tests for saturation, slot recovery, active traffic, and malformed or foreign-source traffic.

The UDP cleanup tests pass, but these changes are not a confirmed fix for ChatGPT stalls. A broader 450 KB TCP diagnostic timed out on both the unchanged baseline and the updated gateway; that issue remains unresolved.

The latest Android changes affect the interface only. Windows source checks and the existing health/reconnection tests pass; Android compilation and APK signature checks pass. The Android redesign has not been visually verified on a live phone in this development environment.
