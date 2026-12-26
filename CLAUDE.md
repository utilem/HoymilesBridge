# HoymilesBridge – Context for Claude

## Goal
Read the live data of my balcony solar plant (Hoymiles micro-inverter) locally and expose it in
**Apple Home** – self-built in Swift, no Home Assistant/Homebridge/cloud. Learning project.

## Hardware & network
- Hoymiles **HMS-xxxW-2T** with integrated Wi-Fi DTU on TCP port **10081** (IP set in the app; unencrypted;
  newer firmware may enable AES-GCM, see `crypt_util.py` in hoymiles-wifi)
- Bridge runs on a **Mac mini M4** as menu bar app `SolarBar` (login item); home hub: Apple TV

## Protocol (reference: Python lib `hoymiles-wifi` 0.7.4)
- One TCP connection per request; poll no faster than every **~30–35 s**
- Frame (big-endian): `"HM"` | command (2) | sequence (2) | CRC16/MODBUS of payload (2) | total length (2) | protobuf
- Use `0xA311` RealDataNew (request type is confusingly named `RealDataNewResDTO`, response `RealDataNewReqDTO`).
  If `ap > 1`, fetch further pages with `cp = 1…ap-1`. `0xA303` returns garbage – do not use
- Scaling: voltage/power/temperature ÷10, current/frequency ÷100, power factor ÷1000, energy in Wh

## Structure
- `HoymilesKit` (DTU client, protobuf, polling schedule), `HAPKit` (own HomeKit Accessory Protocol
  implementation with CryptoKit, no third-party deps), `SolarStore` (SwiftData `DayRecord`),
  `SolarUI` (shared: `PowerCurveChart`, `HistoryView`, `SolarFormat`, `TodayWidget`,
  `SolarStoreService`, `WeatherForecastService`), executable `hoymiles` (CLI)
- `SolarBar/SolarBar.xcodeproj`: menu bar app (`BridgeService`) – HAP server, DTU polling, curve
  upsert every 15 min; prevents idle sleep while the DTU is not offline, re-polls on wake
- Targets `SolarBar iOS` and the watch app (same project; the watch app is a companion of the
  iOS app but runs independently): read the CloudKit-synced store, never write curves;
  `SolarStoreService` deduplicates day records at launch/activation and after CloudKit imports
- Widget extensions for macOS, iOS and watchOS each embed only `TodayWidget`
  (watchOS accessory families via `#if os(watchOS)`)
- Optional Apple Weather cloud cover behind today's curve (macOS + iOS only), app code behind
  `#if WEATHERKIT`; plant location in SolarBar settings, shared via iCloud key-value storage
  (both apps use the store of `<prefix>.SolarBar`, see `SolarBar/Config/Identifiers.xcconfig`)
- HAPKit architecture: see `Sources/HAPKit/ARCHITECTURE.md` – read it only when needed
- Bridge maps 1 W = 1 lux onto a light sensor (aid 1, iid 11); a contact sensor (iid 14,
  "Solar-Erfassung") opens when the DTU is unreachable ≥ 20 min during the usual production
  period (median of the last 7 days) – plus a Mac notification; persistent state in
  `~/Library/Application Support/HoymilesBridge/accessory.json`
- Logging: subsystem `local.hoymiles-bridge`, categories `bridge`/`hap`/`dtu`/`weather`

## Status
Bridge works in the real Home app (pairing, live EVENT updates); macOS, iOS and watchOS apps
and widgets run on the devices. Roadmap, open ideas and the checklist for publishing the repo
are tracked in Claude's memory.

## Project specifics
- Package: macOS 14+ / iOS 17+ / watchOS 10+; avoid external dependencies; take warnings seriously
- Xcode only picks up new files after `touch Package.swift` (scheme `HoymilesBridge-Package`)
- `swift test` in the terminal is not permitted
