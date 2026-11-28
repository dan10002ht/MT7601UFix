# Technical notes

All offsets refer to the x86_64 binary of MediaTek's `RT2870USBWirelessDriver.kext` **5.0.1.35** (bundle `com.Ralink.driver.RT2870USBWirelessDriver`, team ID `ZG5MN8MJ6A`). The binary has symbols, which made the analysis possible. The driver object (`RT2870USBWirelessDriver`, an `IOEthernetController`) is also the adapter structure the code calls `pAd`; it is `0x2B46D8` bytes.

Chip registers can be read from user space with USB vendor request `0x07` (multi-read) and written with `0x02` (two 16-bit halves). That is how the register values below were compared with the Linux `mt7601u` driver.

## Bug 1: empty 2.4 GHz channel list

Symptom: OID scans are accepted but always return 0 networks. The driver sits on channel 1 and never hops.

`BuildChannelList()` returns early unless `PhyMode` (`pAd+0xa855`) is A-band capable (mask `0x1d2c`). For the MT7601 the driver forces `PhyMode` to 0 or 9 (B/G/N), so only the 5 GHz part would be built, and it is skipped too. `ChannelListNum` (`pAd+0x2b06fa`) stays 0, `FirstChannel()` returns 0, and the SYNC state machine ends every scan immediately.

The per-channel master table at `pAd+0x2affaa` (12-byte `CHANNEL_TX_POWER` entries) does contain channels 1–14 with valid power values. The fix copies entries for channels 1–13 into `ChannelList` (`pAd+0x2b026e`) and sets `ChannelListNum = 13`, the same way `BuildChannelList` fills 5 GHz entries.

## Bug 2: TX0 RF gain attenuation

Symptom after bug 1 is fixed: scans work, association with open networks works, but WPA handshakes never complete. A monitor-mode capture on the AP's channel shows **zero** frames from the dongle's MAC.

The driver programs `MT_TX0_RF_GAIN_ATTEN` (MAC `0x13a8`) to `0x00006969`. Linux `mt7601u` uses `0x00006900`. After writing `0x6900` the 4-way handshake completes immediately. The fix rewrites the register when it reads `0x6969`.

## Bug 3: ED-CCA blocks all data transmission

Symptom after bug 2 is fixed: WPA2 association succeeds, but DHCP never gets an answer. macOS keeps sending, and the driver's software TX queue (`pAd+0x2b2728`) grows to hundreds of packets.

`MlmePeriodicExec` contains an ED-CCA (energy-detect CCA, a CE regulatory feature) routine, gated by `pAd+0xaca2`, which `UserCfgInit` sets to 1:

1. It reads the ED-CCA busy timer `MAC 0x1140` about once per second.
2. When the channel is busy more than 850,000 µs per second (the band is crowded, or there is background noise), it sets `pAd+0x2b407b = 1`, saves `TX_PIN_CFG` (`0x1328`) to `pAd+0x2b4094` and clears its PA_PE bits (power amplifier off).
3. It only restores the PA when the busy time drops below 750,000 µs.

While `pAd+0x2b407b` is set, `RTUSBKickBulkOut` takes a different path and never signals the data bulk-out thread, so no data frame is ever sent. Because nothing is sent, no traffic can come back either. In a typical apartment the busy time stays high, so the block is permanent. Hardware ED-CCA is enabled as well (`TXOP_CTRL_CFG` `0x1340` bit 20; Linux writes `0x583f`, the driver `0x1058bf`).

The Linux driver never enables ED-CCA. The fix:

- sets `pAd+0xaca2 = 0`, so the routine is skipped (`MlmePeriodicExec` checks it first),
- clears `TXOP_CTRL_CFG` bit 20,
- if a block is already in place, restores the PA_PE bits of `TX_PIN_CFG` from the saved value and clears `pAd+0x2b407b`.

## Calling the driver

Register writes go through the driver's own `RTUSBReadMACRegister` (`0x56bb8`) and `RTUSBWriteMACRegister` (`0x56d48`), which take the driver's internal lock and use its USB control pipe. They are member functions called as `f(this, pAd, reg, value)`, with `this == pAd`.

Their run-time address is found from the code slide: vtable slot 0 of the driver object points to `~RT2870USBWirelessDriver()` (D1, `0x9d2c6`), and all three functions are in the same `__text` section. Before anything is called or written, the kext compares the prologue bytes of all three functions and checks that the master channel table starts with channels 1..13. On a mismatch it logs and does nothing.

## Other notes

- The menu-bar app talks to the driver through its user client (`IOConnectCallStructMethod`, selector = NDIS-style OID, `| 0x800000` for set). Scan `0x0D81011A`, BSSID list `0x0D010217`, SSID `0x0D010102`, auth mode `0x0D010118`, encryption `0x0D01011B`, infrastructure mode `0x0D010108`, disassociate `0x0D010115`, media state `0x00010114`, RSSI `0x0D010206`.
- The WPA key is passed as a `0x68`-byte block to OID `0x0DF101F3`: `{Length = 0x68, KeyIndex = 0x80000000, KeyLength = 32}` followed by the PMK (PBKDF2-HMAC-SHA1(passphrase, SSID, 4096, 32)) at offset `0x20`. The output buffer must be at least `0x400` bytes.
- Auth/encryption values: open `0/1`, WPA-PSK `4/4`, WPA2-PSK `7/6` (AES) or `7/4` (TKIP).
- Third-party `IOLog` output may not show up in `log show` on systems with heavy kernel log traffic. `sudo dmesg` always works.
