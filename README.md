# MT7601UFix

Makes cheap **MediaTek MT7601U USB Wi-Fi dongles** (USB ID `148f:7601`, sold as "802.11n WLAN", "150Mbps mini Wi-Fi", etc.) work on **macOS Sequoia Hackintoshes** with MediaTek's own `RT2870USBWirelessDriver.kext` 5.0.1.

It has two parts:

- **`MT7601UFix.kext`**: fixes three bugs in the MediaTek driver at runtime, so it can scan, associate and actually send data.
- **`MT Wi-Fi.app`**: a menu-bar Wi-Fi menu that looks like the macOS one (network list, lock icons, password prompt, Keychain, auto-join).

[Tiếng Việt bên dưới ↓](#tiếng-việt)

> **Status:** experimental. Tested on one Hackintosh (x86_64, macOS 15.8.3) with WPA/WPA2-Personal networks. Typical speed: ~30 Mbit/s down, ~17 Mbit/s up.

## What works

| Feature | Status |
|---|---|
| Scanning 2.4 GHz networks (channels 1–13) | ✅ |
| WPA2-Personal (AES), WPA/WPA2 mixed, WPA-Personal (TKIP), open networks | ✅ |
| DHCP, internet, auto-join after boot / replug / drop | ✅ |
| 5 GHz | ❌ the MT7601U is 2.4 GHz only |
| WPA3-only, WEP, WPA2-Enterprise | ❌ not supported by the driver |
| Native macOS Wi-Fi menu, AirDrop, Handoff, Location | ❌ needs an Apple-supported card |
| Captive portals (hotels, cafés) | ⚠️ open a browser yourself, e.g. `http://neverssl.com` |

## Requirements

- x86_64 Hackintosh with OpenCore, macOS 13 or later (tested on 15.8.3).
- **`RT2870USBWirelessDriver.kext` version 5.0.1** (MediaTek, team ID `ZG5MN8MJ6A`). It is **not** included here (it is MediaTek's proprietary binary). It ships in MediaTek's/D-Link's old macOS installers and in community packages. `MT7601UFix` checks the driver's code before it touches anything; with any other version it logs a message and does nothing.

Check your driver version:

```sh
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' RT2870USBWirelessDriver.kext/Contents/Info.plist   # 5.0.1.35
```

You do **not** need the vendor's "Wireless Utility" app. If it is installed, quit it and remove it from Login Items, so it does not fight with `MT Wi-Fi.app`.

## Installation

1. Download `MT7601UFix-x.y.z.zip` from [Releases](../../releases), or build it (see below).
2. Copy `RT2870USBWirelessDriver.kext` **and** `MT7601UFix.kext` to `EFI/OC/Kexts/`.
3. `config.plist → Kernel → Add`, in this order:
   1. `RT2870USBWirelessDriver.kext` (executable `Contents/MacOS/RT2870USBWirelessDriver`)
   2. `MT7601UFix.kext` (executable `Contents/MacOS/MT7601UFix`)
4. Make sure the dongle's USB port is in your USB map. Reboot.
5. Copy `MT Wi-Fi.app` to `/Applications` and open it. To start it at login:

   ```sh
   cp io.github.dan10002ht.MTWiFiMenu.plist ~/Library/LaunchAgents/
   launchctl load ~/Library/LaunchAgents/io.github.dan10002ht.MTWiFiMenu.plist
   ```

6. Optional: hide the stock Wi-Fi icon (it only says "no hardware"): **System Settings → Control Center → Wi-Fi → Don't Show in Menu Bar**.

Check the kext:

```sh
ioreg -l -c MT7601UFix | grep -E 'DriverSupported|ChannelListNum|EdccaDisabled'
```

`DriverSupported = Yes` and `ChannelListNum = 13` mean it is working. The dongle appears as an Ethernet-type interface (usually `en1`) in **System Settings → Network**.

## Using MT Wi-Fi

- Click the Wi-Fi icon in the menu bar and pick a network. Secured networks ask for the password once; it is stored in your login keychain.
- Known networks are joined automatically. "Forget This Network" removes the password.
- Log (no passwords): `~/Library/Logs/MTWiFiMenu.log`.

The app is ad-hoc signed. When you replace it with a new build, macOS may ask once for your **Mac login password** to let it read the saved Wi-Fi passwords: click into the field first, then choose **Always Allow**.

## How it works

`MT7601UFix` attaches to the MediaTek driver as an IOKit client and repairs three things once per second:

1. **Empty 2.4 GHz channel list.** The driver's `BuildChannelList()` only builds the 5 GHz list, so on this 2.4 GHz-only chip every scan ends instantly. The kext fills channels 1–13 from the driver's own per-channel table.
2. **No transmit power.** The driver writes `0x6969` to `MT_TX0_RF_GAIN_ATTEN` (`0x13a8`); the Linux `mt7601u` driver uses `0x6900`. With `0x6969` the dongle receives fine but nothing it sends reaches the air.
3. **ED-CCA blocks all data.** With energy-detect CCA enabled, the driver turns the power amplifier off and stops sending data whenever the 2.4 GHz band is busy more than 85% of the time, which is normal in apartments, and never recovers. Association works, but DHCP never gets out. The kext disables ED-CCA (Linux never enables it) and undoes the block.

It calls the driver's own register functions, after checking their code bytes. Details: [docs/TECHNICAL.md](docs/TECHNICAL.md).

## Building

Requires Xcode Command Line Tools. No Xcode project needed.

```sh
./build.sh          # build/MT7601UFix.kext, build/MT Wi-Fi.app, dist/MT7601UFix-<version>.zip
./build.sh clean
```

## Credits

- The Linux kernel `mt7601u` driver (Jakub Kicinski) for register defaults and documentation of the chip.
- [acidanthera/MacKernelSDK](https://github.com/acidanthera/MacKernelSDK).

## License

[BSD-3-Clause](LICENSE). `RT2870USBWirelessDriver.kext` is MediaTek's and is not covered by this license.

---

## Tiếng Việt

**MT7601UFix** giúp **USB Wi-Fi giá rẻ dùng chip MediaTek MT7601U** (USB ID `148f:7601`, thường ghi "802.11n WLAN", "150Mbps") chạy được trên hackintosh **macOS Sequoia**, dùng driver gốc `RT2870USBWirelessDriver.kext` 5.0.1 của MediaTek.

Gồm hai phần:

- **`MT7601UFix.kext`**: sửa 3 lỗi của driver MediaTek lúc chạy, để dongle quét được mạng, kết nối được và gửi được dữ liệu.
- **`MT Wi-Fi.app`**: menu Wi-Fi trên thanh menu, trông giống menu Wi-Fi của macOS (danh sách mạng, ổ khoá, hỏi mật khẩu, lưu vào Keychain, tự kết nối).

> **Trạng thái:** thử nghiệm. Mới thử trên một máy hackintosh (x86_64, macOS 15.8.3) với mạng WPA/WPA2-Personal. Tốc độ khoảng 30 Mbit/s tải xuống, 17 Mbit/s tải lên.

### Giới hạn

- Chỉ có sóng **2.4 GHz** (chip không hỗ trợ 5 GHz).
- Hỗ trợ mạng không mật khẩu, WPA, WPA2-Personal. **Không** hỗ trợ mạng chỉ WPA3, WEP, mạng doanh nghiệp.
- Không có menu Wi-Fi gốc, AirDrop, Handoff. Mạng có trang đăng nhập (quán cà phê, khách sạn): tự mở trình duyệt vào `http://neverssl.com`.

### Cài đặt (OpenCore)

1. Tải `MT7601UFix-x.y.z.zip` ở mục [Releases](../../releases).
2. Cần thêm `RT2870USBWirelessDriver.kext` **bản 5.0.1** của MediaTek (không kèm trong repo vì là phần mềm độc quyền của MediaTek). Bản khác thì kext sẽ không làm gì.
3. Chép cả hai kext vào `EFI/OC/Kexts/`. Trong `config.plist → Kernel → Add`, đặt `RT2870USBWirelessDriver.kext` trước, `MT7601UFix.kext` ngay sau.
4. Đảm bảo cổng USB cắm dongle có trong USB map, rồi khởi động lại.
5. Chép `MT Wi-Fi.app` vào `/Applications` và mở. Muốn tự chạy khi đăng nhập thì chép `io.github.dan10002ht.MTWiFiMenu.plist` vào `~/Library/LaunchAgents/`.
6. Tuỳ chọn: ẩn icon Wi-Fi gốc trong **Cài đặt hệ thống → Trung tâm điều khiển → Wi-Fi → Không hiển thị trong thanh menu**.

Không cần app "Wireless Utility" của hãng. Nếu đã cài thì tắt nó và bỏ khỏi mục mở khi đăng nhập.

Kiểm tra: `ioreg -l -c MT7601UFix | grep -E 'DriverSupported|ChannelListNum'` phải thấy `DriverSupported = Yes` và `ChannelListNum = 13`.

### Lưu ý

Khi thay app bằng bản build mới, macOS có thể hỏi **mật khẩu đăng nhập máy Mac** một lần để app đọc lại mật khẩu Wi-Fi đã lưu. Bấm vào ô nhập trước rồi gõ, chọn **Always Allow**.
