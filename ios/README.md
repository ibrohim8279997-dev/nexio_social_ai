# NEXIO SOCIAL AI for iPhone

A native Swift/SwiftUI port of the Android app in the parent folder. It is not a wrapper: the rules,
prompts, state machines and database schema are ported one to one, so both apps behave the same and
share data formats (database tables, backup file layout, pairing code).

| | |
| --- | --- |
| Language / UI | Swift 6, SwiftUI |
| iOS | 17+ |
| Storage | SQLite via [GRDB](https://github.com/groue/GRDB.swift), same tables and columns as the Android Room schema (v2) |
| Secrets | iOS Keychain (`ThisDeviceOnly`) |
| Networking | `URLSession`; Anthropic, OpenAI, Groq, OpenAI-compatible; Instagram Graph API; S3 (SigV4) |

## Layout

```
ios/
  Package.swift
  Sources/
    NexioDomain/  pure Swift: models, agents, AI gateway, content workflow, Instagram publisher,
                  backup crypto, video pipeline   (port of :domain)
    NexioData/    provider adapters, Instagram Graph API, S3 host, Keychain  (port of :data)
    NexioStore/   GRDB database, repositories, media storage                 (port of :data/db)
    NexioUI/      SwiftUI screens + AppContainer (needs Xcode to compile)    (port of :app)
  App/            the thin @main app target
  tools/          generators (see below)
```

## Build

1. Install **Xcode** (15+ GB). SwiftUI's macros (`@State`) ship only with Xcode, so `NexioUI` needs it.
2. Core targets build and run on any Mac, even without Xcode: `NEXIO_CORE_ONLY=1 swift build`.
3. Open `NexioSocialAI.xcodeproj` (already in this folder; it uses this folder as a local package, so no setup is needed).
   - Target `NexioSocialAI` > *Signing & Capabilities*: choose your **Team**. The bundle identifier is `com.nexiolab.socialai`.
   - Deployment target is iOS 17.0. The app icon is `App/Assets.xcassets/AppIcon.appiconset/icon-1024.png`.
4. Run on a simulator or a connected iPhone.
5. Tests:
   - App-hosted tests (Keychain): scheme `NexioSocialAI`, *Product > Test*, or
     `xcodebuild test -project NexioSocialAI.xcodeproj -scheme NexioSocialAI -destination 'platform=iOS Simulator,name=<device>'`.
     The Keychain needs the app's entitlements, so these tests cannot run in a bare package test bundle (error -34018).
   - Domain tests: `swift test` from a copy of `Package.swift`, `Sources` and `Tests` without the `.xcodeproj`
     (with the project next to `Package.swift`, `xcodebuild` cannot find the package scheme `NexioCore-Package`).
6. Releasing to TestFlight: see [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md).

## Languages

English, Russian and Uzbek. English and Russian strings are generated (see below). Uzbek lives in
`Sources/NexioUI/Resources/uz.lproj/Localizable.strings` and is edited by hand; a key missing there shows English.
Uzbek covers the shell and API Manager screens, agent names, content statuses, Brand Profile questions and all 170
agent sentences (`Msg`, in `NexioDomain/MsgUz.swift`). Android strings for screens that do not exist on iOS yet
(insights, plan, video, migration) still show English.

## Generated files (do not edit by hand)

| File | Generated from | Command |
| --- | --- | --- |
| `Sources/NexioDomain/Generated/Msg.swift` | `domain/.../i18n/Msg.kt` | `python3 tools/gen_msg.py ../domain/src/main/kotlin/com/nexiolab/socialai/domain/i18n/Msg.kt > Sources/NexioDomain/Generated/Msg.swift` |
| `Sources/NexioUI/Resources/*.lproj/Localizable.strings` | Android `res/values*/strings*.xml` | `python3 tools/gen_strings.py ../app/src/main/res Sources/NexioUI/Resources` |
| `Sources/NexioStore/Schema.swift` | `data/schemas/*/2.json` | `python3 tools/gen_schema.py ../data/schemas/*/2.json > Sources/NexioStore/Schema.swift` |

Wording that names Android ("Android Keystore", "Android stopped this...") is rewritten for iOS by the generators.

## Port status

See [PORTING.md](PORTING.md).
