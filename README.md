# TWS Battery Bar

A macOS menu bar app that shows the battery level of Bluetooth LE earbuds and warns you before they run out, the way AirPods behave on Apple gear. Built for TWS buds that macOS itself ignores, like the OPPO Enco and Redmi lines.

## What it does

- Reads the battery of earbuds connected for audio through the same private interface macOS itself uses to store headset battery reports, so it works while the buds stream sound
- Reads left, right and case battery separately from OPPO, OnePlus and realme buds over the OPPO control channel (Melody service or the oppointeraction service), ported from OppoPodsManager
- Reads left, right and case battery separately from Redmi, Xiaomi and POCO buds over the Xiaomi RCSP channel (the 0000fd2d service), ported from omarchy-headphones
- Falls back to reading the standard Bluetooth LE Battery Service (0x180F, characteristic 2A19) for devices that report only over BLE
- Shows the lowest earbud battery in the menu bar, colored red at the critical threshold
- Lists left, right and case levels in the menu when the device reports them separately
- Posts a macOS notification below the low threshold (default 20%) and again below the critical threshold (default 10%), once per charge cycle
- Polls on a timer (default every 5 minutes), on Check Now, and whenever the menu is opened
- Puts the earbuds back as the default audio output when they are connected but macOS left sound on the built-in speakers (toggle in the menu)
- Keeps the default input off the earbuds so they stay on the high quality audio profile, with a Use earbuds microphone toggle for calls away from the laptop
- Picks the device automatically when it is connected for audio, with a Device submenu to override
- Optional launch at login
- The BLE path connects, reads, disconnects on each check, so the BLE link stays free for the vendor phone app

## Install

```sh
./install.sh
```

This builds the app, copies it to `/Applications` and launches it. Then open the menu bar icon and turn on Launch at login if you want it to start with the Mac.

## Build and run

```sh
./build.sh
open build/TWSBatteryBar.app
```

The first launch asks for Bluetooth and notification permission. Logs land in `~/Library/Logs/TWSBatteryBar.log`.

Development:

```sh
swift build
swift test
```

Move the app out of `build/` (for example to `/Applications`) before enabling Launch at login, because the login item points at the path current at registration time.

## Requirements

- macOS 13 or newer
- Earbuds that expose the standard BLE Battery Service, or that speak one of the vendor protocols above. Most OPPO Enco, realme, Redmi and Xiaomi TWS buds do. If yours uses a vendor protocol the menu says so; open an issue with the model name and the gatt lines from the log file, and device specific support can be added.

## Related projects

- [AirBattery](https://github.com/lihaoyun6/AirBattery) (AGPL-3.0) reads battery for Apple and third party devices. Its MagicBattery reader calls the same private IOBluetoothDevice getters this app uses.
- [omarchy-headphones](https://github.com/ncr/omarchy-headphones) (GPL-3.0) puts battery and noise control for many headphone brands in the Omarchy bar. Its redmi-bridge holds the RCSP framing, the attribute list and the SAFER+ handshake this app ports.
- [OppoPodsManager](https://github.com/Zhaoyi-ya/OppoPodsManager) (GPL-3.0) speaks the OPPO, realme, vivo, Huawei and Xiaomi earbud protocols over BLE and RFCOMM, including per bud and case battery plus ANC control. This app ports its OPPO battery protocol.
- [HeyBuds](https://github.com/abaichuan1017/HeyBuds) (GPL-3.0) is a menu bar assistant built on that protocol work, with per model battery, ANC, EQ and multi device control. It lists the OPPO Enco Buds2 Pro as supported.
- [budsy](https://github.com/vedatkilic/budsy) (MIT) does the same for Samsung Galaxy Buds.
- [Wireless-Device-Battery-Monitor](https://github.com/dfs-/Wireless-Device-Battery-Monitor) (GPL-3.0) covers mice, keyboards and headsets with vendor drivers on macOS and Windows.

## Signing

`build.sh` signs with the first valid codesigning identity on the machine, preferring an Apple Development certificate, or the one named in `CODESIGN_IDENTITY`. A stable identity keeps the Bluetooth and other privacy grants across rebuilds; an ad hoc signature changes every build and makes macOS ask again.

Notifications need an Apple issued certificate. A self signed identity is refused by the notification system with "Notifications are not allowed for this application". Sign in to Xcode with an Apple ID (a free account is enough) so an Apple Development certificate exists, then rebuild; the app picks it up automatically.

## LE Audio and two way high quality audio

Two way high quality audio, music and mic at the same time with both at high quality, needs Bluetooth LE Audio with LC3 and isochronous channels. The OPPO Enco Buds2 Pro list AAC and SBC only, with no LC3 or LE Audio, so no software on the Mac can give them that. macOS also does not expose LE Audio to third party apps: CoreBluetooth has no isochronous channel API, and Apple's LE Audio support covers its own devices. A software LE Audio host on macOS would need raw HCI access through a separate dongle plus a full host stack; the open source implementations (BlueZ with PipeWire on Linux, Zephyr on embedded, Android) are all outside macOS. Until then the choice is A2DP output with the built in mic, or the buds' mic on the call profile, which is what the mic switch controls.

On Apple Silicon the realistic route is a Linux install: Asahi Linux has Bluetooth support on M1 and M2 since kernel 6.2, and Omarchy ships an Apple Silicon port. With BlueZ and PipeWire, LE Audio buds can run unicast LC3 there. A container on macOS cannot do it, because LXC needs a Linux kernel and the built in controller cannot be passed through to a VM.

## Notes

- The classic path reads batteryPercent getters on IOBluetoothDevice. Those methods are not in the public headers, so the app verifies each selector exists with an unsigned char return type before every call and treats 0 as no data; if they disappear in a future macOS the app falls back to the BLE path.
- With three battery values the app labels them Left, Right, Case in the order the device reports them. A few models report them in a different order; the labels may then be swapped, but the warnings always use the lowest of the first two values.
- The menu bar always shows the minimum of the first two values, which for standard layouts is the weakest earbud.
- The output guard runs on every check. If you deliberately listen on the laptop speakers while the buds sit connected, turn off Keep earbuds as output in the menu.
- The microphone guard watches the system default input and moves it off the buds right away, so apps that follow the default keep the buds on A2DP. Apps that pick the buds' mic explicitly can still switch them to the call profile. Turn on Use earbuds microphone when you are away from the laptop and need their mic.
- Turning the mic switch off, or clicking Reconnect earbuds, closes and reopens the classic link so the buds renegotiate A2DP when they stayed on the call profile. Audio drops for a couple of seconds during the reconnect.
- The OPPO Enco Buds2 Pro exposes its control channel as the oppointeraction service; the app reads left, right and case from it and falls back to the single system value when the channel is unavailable.
- The Redmi Buds 3 Pro answers nothing on the RCSP channel until a SAFER+ handshake is done, so the app runs that handshake for that model only. Every other Redmi, Xiaomi and POCO model answers the battery query directly. The channel is the 0000fd2d service on the classic link, and the buds repeat their own announcements until they are answered, which the app does in every stage of the read.

## License

GPL-3.0-or-later, see LICENSE. The OPPO Melody protocol implementation in `Sources/OppoBudsProtocol` and the RFCOMM client in `Sources/TWSBatteryBar/OppoRFCOMMClient.swift` are ported from [OppoPodsManager](https://github.com/Zhaoyi-ya/OppoPodsManager), Copyright (C) 2026 Zhaoyi-ya, GPL-3.0-or-later. The Xiaomi RCSP framing and the SAFER+ routine in `Sources/XiaomiBudsProtocol` and the RFCOMM client in `Sources/TWSBatteryBar/XiaomiRFCOMMClient.swift` are ported from [omarchy-headphones](https://github.com/ncr/omarchy-headphones), GPL-3.0-or-later.
