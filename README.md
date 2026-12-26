# HoymilesBridge

Reads live data from a Hoymiles HMS-W-2T micro-inverter (integrated Wi-Fi DTU) locally over
TCP port 10081 and publishes the PV power to **Apple Home** as a light sensor (1 W = 1 lux).

No cloud account, no Home Assistant or Homebridge, and no third-party dependencies – the HomeKit
Accessory Protocol (HAP) is implemented from scratch on top of Foundation, Network.framework,
CryptoKit and `os.Logger`.

Besides being a working bridge, the repository is meant as an example of:

- a **HomeKit Accessory Protocol server** in pure Swift (Pair Setup with SRP-6a, Pair Verify,
  encrypted sessions, event notifications) – see [`HAPKit`](#hapkit)
- the **Hoymiles DTU protocol** (framing, CRC, hand-written protobuf) – see [`HoymilesKit`](#hoymileskit)
- a **Bonjour live server** that pushes values from the Mac to the iPhone app in the local
  network – see [SolarBar iOS](#solarbar-ios)

Tested with a Hoymiles HMS-xxxW-2T (DTU software V00.01.05, unencrypted communication).

## Requirements

- Hoymiles inverter with integrated Wi-Fi DTU (e.g. HMS-xxxW-2T) connected to your
  home Wi-Fi, see [below](#connecting-the-inverter-to-wi-fi)
- A Mac that stays on during the day (SolarBar runs as a login item)
- Xcode 27.2 or later for the apps: the project uses the JSON project format (`project.xcproj`).
  The apps target macOS 26.6 / iOS 27 / watchOS 27, the Swift package itself
  macOS 14 / iOS 17 / watchOS 10
- For the iPhone/watch apps and CloudKit sync: a paid Apple Developer account, see
  [Using your own identifiers](#using-your-own-identifiers)

## Connecting the inverter to Wi-Fi

Out of the box the DTU only opens its own access point (`DTU…`, password on the device label).
The DTU is powered by the panels, so do this while the sun is shining. Connect it to your home
Wi-Fi in one of these ways:

- iPhone app: inverter sheet (ⓘ) → *Connect to Wi-Fi…*
- CLI (run the commands in the repository folder), with your computer on the DTU's access point:

  ```sh
  swift run hoymiles 10.10.100.254 set-wifi
  ```

  It asks for the Wi-Fi name and password and for the access point password, which it writes
  back explicitly. It can also move a DTU that is already in your network to another Wi-Fi.

> **Warning:** do not use `set-wifi` of hoymiles-wifi. It writes the whole configuration back,
> including the access point password exactly as read from the device. On an HMS-W-2T that
> value was once 20 opaque bytes; afterwards the access point rejected the password on the
> label. Recovery: unplug the inverter's AC plug twice for 7–10 s each (as advised by Hoymiles
> support); this restores the access point password but keeps the stored Wi-Fi settings.

1. Connect the inverter to your home Wi-Fi as described above.
2. Find the address the DTU got (takes a few seconds; it asks every address of your local
   networks on port 10081):

   ```sh
   swift run hoymiles scan
   ```

3. Make this address permanent in your router (e.g. *Home Network → Network* on a FRITZ!Box:
   *Always assign this network device the same IPv4 address*) and check that the DTU answers:

   ```sh
   swift run hoymiles <dtu-ip>
   ```

4. Enter this address as *DTU address* in SolarBar's settings (gear menu → *Settings…*).

Tips:

- Most Hoymiles DTUs only support 2.4 GHz Wi-Fi.
- Avoid DTU firmware updates: newer firmware can switch to encrypted communication
  (see [Notes](#notes)).
- Nothing in this project needs internet access for the DTU; you may block it in the router.

## Try it

```sh
swift test                              # protocol + HAP tests (Swift Testing)
swift run hoymiles scan                 # find the DTU in the local networks
swift run hoymiles <dtu-ip>             # read the inverter once
swift run hoymiles <dtu-ip> --watch     # every 35 s, stop with Ctrl-C
swift run hoymiles <dtu-ip> info        # serial numbers and firmware versions
swift run hoymiles <dtu-ip> history     # today's power curve
swift run hoymiles <dtu-ip> history 2 --pages  # diagnostics, see below
swift run hoymiles <dtu-ip> config      # network settings (passwords are not shown)
swift run hoymiles <dtu-ip> config --show-secrets  # also the stored passwords
swift run hoymiles <dtu-ip> set-wifi    # join the DTU to a Wi-Fi network, see above
```

`history <n>` passes `requested_day = n`: the DTU then returns the last n days
plus today so far as one concatenated curve (60 s steps, nights omitted,
25 zero values between days). Only for n = 1 and 2 does it report a valid
start time; from n = 3 on `absoluteStart` is `0xFFFFFFFF`, so the time axis
of older days is unknown. SolarBar therefore only uses today's curve.
`--pages` prints the raw header of every page.

## SolarBar (menu bar app)

`SolarBar/SolarBar.xcodeproj` builds the menu bar app that runs the HomeKit bridge permanently:
it polls the DTU, publishes the power via HAP and stores today's power curve every 15 minutes.
The popover shows the current power, today's curve, per-PV-port values, inverter temperature,
grid voltage/frequency, the lifetime energy and the DTU/inverter firmware versions; *History…* opens a window with daily/monthly
yields and the curve of any recorded day. The DTU address and *Launch at login* are set in
*Settings…* (gear menu); until an address is set, the popover shows a hint. All apps and widgets
are localized in English and German.

While the accessory is not paired, the popover shows the setup code. In the Home app choose
*Add Accessory → More options…*, select the accessory and enter the code.

| What | Where |
|---|---|
| Identity, setup code, pairings | `~/Library/Application Support/HoymilesBridge/accessory.json` (mode 0600, contains the private key) |
| Power curves (SwiftData, synced via CloudKit `iCloud.<prefix>.HoymilesBridge`) | `~/Library/Group Containers/group.<prefix>.HoymilesBridge/Library/Application Support/SolarStore.store` |
| Unified log | subsystem `local.hoymiles-bridge`, categories `bridge`, `hap`, `dtu`, `weather` |

```sh
log stream --level info --predicate 'subsystem == "local.hoymiles-bridge"'  # live, incl. watt lines
log show --last 12h --predicate 'subsystem == "local.hoymiles-bridge"'      # state changes
```

Deleting `accessory.json` resets the bridge: a new identity and setup code are created and the
accessory has to be removed from and re-added to the Home app.

### Storage size

Each day is one `DayRecord` holding the DTU's power curve as 2 bytes per sample. The DTU delivers
one sample per minute, so a December day (~8 h of production, ~480 samples) takes about 1 KB and
a long summer day about 2 KB – roughly 0.5 MB of curve data per year. Measured after 8 days:
7.5 KB of curves, while the store files on disk (SQLite incl. `-wal`/`-shm`, persistent history
and CloudKit mirroring metadata) occupied 3.6 MB. That overhead is largely fixed and does not
grow in proportion to the recorded days.

### Sleep

The DTU is powered by the panels and goes offline at dusk. While it is online (or being
connected to) SolarBar prevents idle system sleep; once it counts as offline the Mac may sleep
again. After waking up, SolarBar polls the DTU right away.

Every curve fetch returns the whole day so far, so the Mac only has to wake up once while the
sun is up. A daily wake time that is safely after sunrise all year round is enough:

```sh
sudo pmset repeat wakeorpoweron MTWRFSU 11:00:00   # schedule the daily wake
pmset -g sched                                     # show it
sudo pmset repeat cancel                           # remove it
pmset -g assertions | grep -i solarbar             # check the sleep assertion
```

macOS sometimes stops running Core Data's CloudKit export task while the menu bar app stays in
the background, even while the Mac is awake: the curve is still stored locally every 15 minutes,
but not uploaded. On the iPhone this is easy to miss, because in the local network *Today* shows the
live values from the Mac. Activating the app gets the export going again, and so does a relaunch
in the background. SolarBar therefore logs "CloudKit export stalled" when a save is not exported
within five minutes and relaunches itself in the background ("Relaunching to restart the
CloudKit export"), at most once per hour; the HomeKit sensor is unreachable for a few seconds.

```sh
log show --last 3d --predicate 'subsystem == "local.hoymiles-bridge" AND eventMessage CONTAINS "CloudKit export"'
log show --last 3d --predicate 'process == "SolarBar" AND eventMessage CONTAINS "Finished export"'
```

## SolarBar iOS

The `SolarBar iOS` target in the same Xcode project shows the data on the iPhone. It has no
connection to the DTU; it reads the store that the Mac syncs via CloudKit, so *Today* is as fresh
as the last upload (every 15 minutes while the inverter is online) plus the CloudKit delay.
In the same local network, the app also finds SolarBar via Bonjour (`_solarbar._tcp`) while it
is active: the Mac pushes a length-prefixed JSON snapshot (4-byte big-endian length; power, yield, today's curve, PV ports, temperature,
grid) after every DTU poll, and *Today* shows these live values instead of the CloudKit data.
The connection is unencrypted and read-only. Server: `SolarBar/SolarBar/LiveServer.swift`,
client: `SolarBar/SolarBar iOS/LiveClient.swift`, payload: `Sources/SolarStore/LiveSnapshot.swift`. The watch cannot do this, because watchOS only
allows low-level networking for audio streaming and VoIP apps (TN3135).

> **Note:** The Mac only registers `_solarbar._tcp` if mDNSResponder can read SolarBar's
> Info.plist (`NSBonjourServices`). Builds started from Xcode's default DerivedData folder in
> `~/Library` are not readable for it, so the registration fails with `NoAuth (-65555)` right
> after "Live server ready". Run SolarBar from `/Applications` (Product › Archive › Export), or
> move DerivedData outside your home folder (Xcode › Settings › Locations, e.g.
> `/Users/Shared/DerivedData`).

*Today* shows the yield, the last value, the curve, peak (with time) and lifetime energy; with
live values it adds one tile per PV string (power, voltage, current, yield and share of the
current power) plus inverter temperature and grid values. *History* is the
same view as on the Mac. The app only merges duplicate day records after CloudKit imports and
never writes curves.

Before a TestFlight or App Store build, deploy the CloudKit schema to Production in the CloudKit
Console (Xcode builds use the Development environment).

## Weather forecast (optional)

With the compilation condition `WEATHERKIT` (set in the `SolarBar` and `SolarBar iOS` targets),
today's curve on the Mac and the iPhone shows the hourly Apple Weather forecast: each daylight
hour is shaded by its cloud cover, with the weather symbol along the top, and the chart spans
the whole daylight period. The location of the plant is entered as latitude/longitude in
SolarBar's *Settings…* (or taken once from the Mac via *Use Current Location*) and shared with the iPhone via iCloud key-value storage; the forecast is
fetched at most every 30 minutes. On the iPhone a toolbar button hides it. Code:
`Sources/SolarUI/WeatherForecast.swift`, `PowerCurveChart(forecast:)`.

Requirements: the WeatherKit capability for both app IDs, **and** *WeatherKit* under *App
Services* on the identifier page in the developer portal (it may take a while until tokens are
issued; until then the log shows "WeatherKit could not generate an authentication token"), plus
iCloud *Key-value storage*. Both apps use the store `$(TeamIdentifierPrefix)<prefix>.SolarBar`.
To build without WeatherKit, remove `WEATHERKIT` from `SWIFT_ACTIVE_COMPILATION_CONDITIONS` and
the `com.apple.developer.weatherkit` entitlement.

## SolarBar Watch

The watch app is a companion of the iOS app but runs independently: it syncs the same CloudKit
container itself and shows today's yield, last value, curve, peak and lifetime energy. Like the
iPhone it never writes curves and only merges duplicates. Watch background imports are rarer
than on the iPhone, so the watch is usually a bit behind.

While today's record is missing, the watch shows the time of the last CloudKit import in this
session, the number of locally stored days, the latest stored day and the iCloud account status.
If imports arrive but the latest day stays at yesterday, the Mac has not uploaded today's curve.

## Widgets

All three platforms embed the same `TodayWidget` from `SolarUI`, which reads the App Group store
read-only and shows the last stored curve sample (not a live value):

| Platform | Families |
|---|---|
| macOS, iOS | small (kWh, last power, age), medium (+ curve) |
| watchOS | rectangular (kWh, last power, mini curve), circular (kWh), inline |

SolarBar reloads the timelines after every curve upload, the iOS and watch apps after every
CloudKit import; a 15-minute timeline refresh is the safety net.

## Structure

| Target | Purpose |
|---|---|
| `HoymilesKit` | DTU protocol and TCP client |
| `HAPKit` | HomeKit Accessory Protocol server |
| `SolarStore` | SwiftData `DayRecord` with the daily power curve, month/year aggregation |
| `SolarUI` | Shared by the apps: power curve chart, history, today widget, `SolarStoreService` (CloudKit store for the read-only apps), WeatherKit forecast |
| `hoymiles` | CLI that prints the current readings |
| `SolarBar` (Xcode project) | Menu bar app: HomeKit bridge, DTU polling, curve storage |
| `SolarBar iOS` (Xcode project) | iPhone app: today's curve and history from CloudKit |
| `SolarBar Watch` (Xcode project) | Watch app: today's curve from CloudKit |
| Widget extensions (Xcode project) | `TodayWidget` for macOS, iOS and watchOS |

### HoymilesKit

| File | Contents |
|---|---|
| `Frame.swift` | 10-byte header: `"HM"`, command, sequence, CRC16, length (big-endian) |
| `CRC16.swift` | CRC-16/MODBUS over the payload |
| `Protobuf.swift` | Minimal proto3 encoder/decoder (varints + length-delimited) |
| `RealDataNew.swift` | Request/response for command `0xA311`, scaled to V, A, W, Hz, °C |
| `InformationData.swift` | Command `0xA301`: serial numbers and firmware versions of DTU and inverters |
| `AppGetHistPower.swift` | Command `0xA315`: today's power curve (60 s steps, paged) |
| `DTUClient.swift` | `actor` using `NWConnection`, one TCP connection per request, timeout |
| `PollingSchedule.swift` | Offline detection: after 3 failures in a row report 0 W and poll every 300 s |

### HAPKit

Organized by feature; see [`Sources/HAPKit/ARCHITECTURE.md`](Sources/HAPKit/ARCHITECTURE.md)
for how the pieces fit together. The tests in `Tests/HAPKitTests/` mirror this layout.

| File | Contents |
|---|---|
| `Server/HAPServer.swift` | `actor` using `NWListener`, pushes value changes to subscribed controllers |
| `Server/HAPConnection.swift` | Per-connection state and request routing |
| `Server/HAPAccessoryState.swift` | Accessory-wide state: identity, setup code, pairings, database |
| `Transport/HTTP.swift` | Incremental HTTP/1.1 request parser and response serializer |
| `Transport/SecureChannel.swift` | Encrypted HAP frames (≤ 1024 bytes) after Pair Verify |
| `Pairing/Pairing.swift` | Accessory identity (device ID + Ed25519 key), pairings, setup code |
| `Pairing/Setup/PairSetup.swift` | Pair Setup M1–M6 |
| `Pairing/Setup/PairSetupRules.swift` | Accessory-wide rules: unavailable when paired, one attempt at a time, max. 100 failures |
| `Pairing/Setup/SRP.swift` | SRP-6a server (3072-bit group, SHA-512) |
| `Pairing/Setup/BigUInt.swift` | Arbitrary-precision integers (Montgomery modPow) for SRP |
| `Pairing/Verify/PairVerify.swift` | Pair Verify M1–M4 (X25519 + Ed25519), session keys |
| `Pairing/Management/PairingsEndpoint.swift` | `POST /pairings` (add, remove, list) |
| `Accessories/AccessoryDatabase.swift` | Accessories → services → characteristics, `GET /accessories`, light sensor factory |
| `Accessories/CharacteristicsEndpoint.swift` | `GET` / `PUT /characteristics`, event subscriptions, `EVENT/1.0` notifications |
| `Discovery/Bonjour.swift` | `_hap._tcp` advertisement and TXT record |
| `Persistence/Storage.swift` | JSON persistence of identity and pairings |
| `Core/TLV8.swift` | TLV8 codec incl. fragmentation of values > 255 bytes |
| `Core/CryptoHelpers.swift` | SHA-512, HKDF-SHA-512, ChaCha20-Poly1305 helpers |

## Scaling of raw values

| Value | Factor |
|---|---|
| Voltage, power, temperature | ÷ 10 |
| Current, frequency | ÷ 100 |
| Power factor | ÷ 1000 |
| Energy | Wh, unscaled |

## Notes

- The firmware dislikes fast polling: keep at least ~30 s between requests.
- At night the inverter is off and requests fail or time out. That is expected; the bridge then
  reports 0 W and polls less often until the DTU answers again.
- The Home app shows light levels rounded to whole lux, so 4.4 W appears as 4 lux.
- Outage alert: if the DTU does not answer for 20 minutes during the usual production period
  (median of the last 7 recorded days, 30 minutes margin at dawn and dusk), SolarBar posts a
  notification on the Mac and opens the contact sensor "Solar-Erfassung" of the accessory. Turn
  on its notifications in the Home app to get the alert on iPhone and Apple Watch, too. During
  the usual production period the Mac does not idle-sleep, even while the DTU is offline.
- Newer firmware can enable encrypted communication (AES-GCM). This device currently answers
  unencrypted; if that changes after an update, see `crypt_util.py` in hoymiles-wifi.

## Using your own identifiers

All signing identifiers derive from two build settings in `SolarBar/Config/Identifiers.xcconfig`.
To build with your own Apple Developer account, create `SolarBar/Config/Local.xcconfig` (ignored by
git) with your values:

```
DEVELOPMENT_TEAM = ABCDE12345
BUNDLE_ID_PREFIX = com.yourdomain
```

| Identifier | Derived value |
|---|---|
| Bundle IDs | `<prefix>.SolarBar`, `<prefix>.SolarBar-iOS`, … (all six targets) |
| App Group | `group.<prefix>.HoymilesBridge` |
| iCloud container | `iCloud.<prefix>.HoymilesBridge` |
| Key-value store | `$(TeamIdentifierPrefix)<prefix>.SolarBar` (shared by the macOS and iOS app) |

The entitlements use `$(BUNDLE_ID_PREFIX)` directly; the Swift code reads the prefix from the
`SolarStoreIdentifierPrefix` key in each target's Info.plist. Register the App Group and the iCloud
container in the developer portal (Xcode does this automatically with automatic signing).

## Next steps

- More DTU data: alarm list, network diagnostics

## Credits and disclaimer

The DTU protocol is based on [hoymiles-wifi](https://github.com/suaveolent/hoymiles-wifi)
(Python) by suaveolent. This project is not affiliated with or endorsed by Hoymiles or Apple.
HomeKit and Apple Home are trademarks of Apple Inc. Use at your own risk.

## License

MIT, see [LICENSE](LICENSE).
