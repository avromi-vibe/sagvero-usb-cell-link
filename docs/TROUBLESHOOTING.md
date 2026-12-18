# Troubleshooting

## Connection says connected but pages fail

USB authorization, relay startup, and network-adapter startup are separate from working cellular internet. Read the app's internet-check status. A failed check does not automatically remove the adapter: subsequent checks can report recovery without interrupting otherwise usable connections.

The check uses HTTPS through the explicit phone relay. It is not proof that every Windows application, DNS route, filter rule, or website works. Check whether ordinary websites work directly on the phone's mobile data and note whether a retry changes the result.

## USB loss and recovery

After a confirmed working connection drops, the Windows app retries while its window remains open, using increasing delays capped at one minute. It cannot restore a connection until the phone and USB interface respond again. Disconnect and closing the app cancel retries. Initial setup or authorization failures still need attention.

Do not treat an invalid debugging packet as a reason to disable validation. Record the visible error and time. A reconnect error after a dropped stream does not by itself identify a faulty cable, a phone crash, or a Windows crash.

## Logs

Windows diagnostics now include `UDPRejected`, `UDPIdleReaped`, `UDPPacketsSent`, and `UDPPacketsReceived`. The gateway reclaims associations after 60 seconds without valid forwarded UDP traffic. All 32 associations can still be occupied by active traffic; a rejection count helps distinguish that condition from a general internet failure. The cleanup change is not a confirmed fix for ChatGPT streaming stalls.

User connection logs are stored under `%LOCALAPPDATA%\USBCellLink`. Protected adapter/service session logs are stored under `%PROGRAMDATA%\Sagvero\USBCellLink`. These files are runtime state, not repository source. Installer and Windows Event Viewer records can help distinguish an app process crash from an internet or USB interruption.

Record the app version, Windows version, Android version, whether the window stayed open, and the approximate time. Share only the smallest relevant excerpt after removing personal data. Avoid posting full diagnostic archives, account pages, debug keys, or private certificates.

## Test coverage limits

Local UDP tests cover datagram framing, large packets, concurrent associations, fragment rejection, and cleanup. Local TCP tests cover transfer integrity and lifecycle behavior. Windows Java half-close and empty-UDP behavior have shown host-specific limitations in testing; local simulated tests are not a substitute for live Android verification.

Windows taskbar pins created by an earlier version may need to be unpinned and recreated from the updated Start menu shortcut once. The current window and shortcut use a stable application identity and matching Sagvero icon.
