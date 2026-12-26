# HAPKit Architecture

HAPKit is a small HomeKit Accessory Protocol (HAP) server for IP accessories, built only on
Foundation, CryptoKit and Network.framework. It knows nothing about Hoymiles: the app builds an
accessory database, starts the server and pushes new values into it.

## Principle: pure core, thin I/O shell

Exactly one type performs network I/O: `HAPServer` (an `actor` with `NWListener` and
`NWConnection`). Everything else is a pure value type that takes bytes or requests and returns
bytes or responses. That is why almost the whole protocol can be tested without a network –
`TestController` and `VerifyController` in the tests play the part of the iPhone.

```
┌─────────────────────────────────────────────────────────────────┐
│ App (e.g. SolarBar)                                             │
│   HAPStorage.loadOrCreate → HAPServer.start → setValue(...)     │
└───────────────┬─────────────────────────────────────────────────┘
                │
┌───────────────▼──────────── I/O shell ──────────────────────────┐
│ HAPServer (actor)          NWListener, Bonjour, connection list │
│   owns: HAPAccessoryState  +  [UUID: HAPConnection]             │
└───────────────┬─────────────────────────────────────────────────┘
                │ receive(bytes, state: &state) → HAPConnectionOutput
┌───────────────▼──────────── pure core ──────────────────────────┐
│ HAPConnection   (one per TCP connection, routing)               │
│   SecureChannel.decrypt → HTTPRequestParser → route()           │
│        │                                                        │
│        ├─ /pair-setup   → PairSetupSession  (SRP → BigUInt)     │
│        ├─ /pair-verify  → PairVerifySession (X25519/Ed25519)    │
│        │                     └─ yields SessionKeys → SecureChannel
│        └─ verified only:                                        │
│             /accessories     → HAPAccessoryDatabase.json()      │
│             /characteristics → HAPCharacteristicsEndpoint       │
│             /pairings        → HAPPairingsEndpoint              │
│   HTTPResponse.serialized → SecureChannel.encrypt               │
└─────────────────────────────────────────────────────────────────┘
  Building blocks: TLV8 · CryptoHelpers (HKDF, ChaCha20-Poly1305)
```

## Features (folders)

| Folder | Responsibility |
|---|---|
| `Server/` | `HAPServer` (networking, Bonjour registration, events to subscribers), `HAPConnection` (per-connection state machine and routing) and the shared `HAPAccessoryState` |
| `Transport/` | HTTP/1.1 parsing/serialization and the encrypted frame layer (`SecureChannel`) |
| `Pairing/` | Identity, pairings and setup code; `Setup/` (SRP-based Pair Setup), `Verify/` (per-connection Pair Verify), `Management/` (`POST /pairings`) |
| `Accessories/` | Accessory database and the `/characteristics` endpoint incl. EVENT messages |
| `Discovery/` | `_hap._tcp` Bonjour TXT record |
| `Persistence/` | JSON storage of identity, setup code, pairings and configuration number |
| `Core/` | Shared building blocks: TLV8 codec and crypto helpers |

Dependencies point inwards: `Server` uses all features, features use `Transport` and `Core`,
`Core` uses nothing but Foundation and CryptoKit.

## Who owns which state

| State | Lifetime | Owner |
|---|---|---|
| `AccessoryIdentity`, `SetupCode`, `pairings`, `c#`, database digest | persistent | `HAPAccessoryState` → `HAPStorage` (JSON) |
| `HAPAccessoryDatabase` (values) | process | `HAPAccessoryState.database`, rebuilt by the app on every start; `adopt(_:)` increments `c#` when its digest changes |
| Pair Setup lock, failed attempts | process | `HAPAccessoryState`, rules in `Pairing/Setup/PairSetupRules.swift` |
| Parser buffer, running Setup/Verify session, `SecureChannel`, `controller`, `subscriptions` | connection | `HAPConnection` |

`HAPConnection` changes shared state only through `inout state` and reports side effects in
`HAPConnectionOutput` (persist pairings, close other connections, log lines). The server carries
them out. This keeps the protocol logic free of I/O.

## Lifecycle of a connection

1. **Plain text:** only `/pair-setup` and `/pair-verify` are allowed; everything else gets 470.
2. **Pair Setup** (once per controller, M1–M6): SRP proves knowledge of the setup code, then the
   long-term Ed25519 keys are exchanged. Result: a `Pairing` that the app persists.
3. **Pair Verify** (on every connection, M1–M4): ephemeral X25519 exchange, signed with the stored
   long-term keys, yields `SessionKeys`. The M4 response is still plain text; afterwards the
   connection switches to `SecureChannel`.
4. **Encrypted:** the controller reads `/accessories`, reads/writes `/characteristics` and
   subscribes via `ev`. `HAPServer.setValue(_:for:)` sends EVENTs to every subscribed connection.

## Reading order

For learning the protocol, read the files in this order: `Core/TLV8.swift` →
`Pairing/Setup/SRP.swift` → `Pairing/Setup/PairSetup.swift` → `Pairing/Verify/PairVerify.swift` →
`Transport/SecureChannel.swift` → `Transport/HTTP.swift` → `Server/HAPConnection.swift` →
`Accessories/` → `Server/HAPServer.swift`.
