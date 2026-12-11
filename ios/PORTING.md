# Porting status

Verified = compiled and exercised by a script against a real SQLite file and fake providers, on a Mac.
Written, unverified = written but not compiled, because it needs Xcode (SwiftUI macros, iOS SDK).

## Done and verified

| Area | Android | iOS |
| --- | --- | --- |
| Models, enums, localisation (170 sentences, en/ru) | `domain/model`, `i18n/Msg.kt` | `NexioDomain` |
| AI gateway: routing, retry, fallback, budget hard stop, ledger | `AiGateway.kt` | `AI/AiGateway.swift` |
| Cost calculation and expense summary | `Cost.kt` | `AI/Cost.swift` |
| Agent engine, QC loop, plan parsing | `AgentEngine.kt` | `Agents/` |
| Content workflow, planner, duplicate detection | `content/` | `Content/` |
| Brand fields | `brand/BrandFields.kt` | `Brand/` |
| Instagram publisher state machine | `InstagramPublisher.kt` | `Instagram/InstagramPublisher.swift` |
| Backup encryption (AES-256-GCM STREAM, PBKDF2) | `BackupCrypto.kt` | `Backup/BackupCrypto.swift` |
| Pairing code, path validation, manifest types | `Archive.kt` | `Backup/BackupCrypto.swift` |
| Video pipeline | `VideoPipeline.kt` | `Video/VideoPipeline.swift` |
| Provider adapters (Anthropic, OpenAI-family) | `data/ai` | `NexioData/AI` |
| Instagram Graph API, S3 host (SigV4) | `data/instagram` | `NexioData/Instagram` |
| Keychain credential store | `KeystoreCredentialStore.kt` | `NexioData/Security` (compiles; Keychain not exercised outside an app) |
| SQLite schema and all repositories | `data/db`, `repository` | `NexioStore` |
| Media storage | `LocalMediaRepository.kt` | `NexioStore/LocalMediaRepository.swift` |

Found while porting: with a link that fails only on the final publish call, the Android run loop
(`runLocked`) would reconcile and publish again immediately in a hot loop. The iOS port stops the run
when a publish leaves the post uncertain. The same change is worth making in the Kotlin code.

## Compiles and builds, not yet run by a person

`NexioUI` builds with Xcode (simulator SDK). Nobody has exercised it on a device or walked through every screen,
so treat the behaviour as unverified:
Home (greeting, Main Agent status, this month's content by status, spend against budget, images/videos created, quick
actions, Settings from the header), Agents (cancel, approve/reject, per-agent usage, activity log), Brand Profile
(step-by-step interview that resumes, monthly "what changed?", logo, edit history, what the agents read), AI Expenses
(day/week/month/year, budget and alerts, rate snapshot per request), API Manager (fallback order, remove key with
confirmation), Settings (owner name, notifications requested only when switched on, storage, privacy, licenses),
Uzbek language, dark navy default with five tabs, display currency with a manual rate, an "ask before paid agent runs" setting.

## Verified by running tests

72 app-hosted tests (`NexioSocialAITests`, Swift Testing) and 1 domain test pass on the iOS Simulator. Not run on a physical device.

- Keychain (8): store, replace, delete, masking, unsafe aliases, services stay separate.
- Backup crypto (about 25 cases): round trips across chunk edges (0, 1 MiB - 1, 1 MiB, 1 MiB + 1, 2.5 MB), wrong password, any changed header or body byte, truncation, junk files, absurd iteration counts, password never in the file.
- Path validation and pairing code: traversal and odd names, a symlink inside the root pointing outside (this found a real hole, now fixed), QR expiry, malformed codes, only session/key/expiry in the QR.
- AI gateway with scripted providers: ledger row with the rate used, estimated vs measured, retries then fallback, no fallback on invalid requests, monthly hard stop, unpriced model under a limit, missing key, disabled provider.
- Store: brand profile, settings, budget default row, spend since, price snapshots, content status counts, data survives reopening the file.
- Media usage and deletion: finds the logo, posts and carousels that use a file, deletion clears every reference (approved posts go back to review), originals are never touched, identical bytes are stored once.
- Data protection class applied to the store and to new media files (the Simulator does not report the class, so on a device this is still unverified).
- Content rules, cost maths, expense summary, brand fields, display currency, and every `Msg` sentence has Uzbek with matching placeholders.

Not covered: any UI flow (tests do not tap through screens), and the radio layer of the transfer (Multipeer Connectivity needs two real devices). The transfer protocol itself is tested over an in-memory link.

Found and fixed while writing them: `NexioDatabase.inMemory()` never worked (WAL cannot use `:memory:`; it is now a temporary file), and `PathValidator.resolve` accepted a path through a symbolic link that leads outside the folder.

Checked by looking at the running app in the simulator (iPhone and iPad Pro 13): Home, Agents, Settings, interview, largest text size on Home (found and fixed words breaking mid-way).

## Built since (builds, checked by looking at the running app, not on a device)

Onboarding (splash, welcome, workspace, privacy, ready; resumes after the app is killed), Content Calendar (month, week, agenda, status filter, reschedule, AI draft and AI month plan with a cost confirmation), Content Detail (edit, approve, schedule in the app, duplicate, delete, history), Media Library (system Photos picker, Files import, grid and list, search, detail, safe delete), Security Center (real state of keys, storage, permissions), privacy manifest, dark launch screen.

## Not started

- Video Studio screens and the AVFoundation renderer (photo-to-video), video editor and export
- Analytics / Insights screens and charts (Swift Charts)
- Instagram Manager screen (sign-in with `ASWebAuthenticationSession`, hosting settings, publish history)
- Done: `BackupService` (snapshot, own ZIP, staging, restore journal with rollback), `Migration.swift` (QR key, matching code, transfer protocol), `MultipeerTransport` (radio), `MigrationView`. A transfer cannot resume: if the link drops it starts again with a new QR code.
- Background work: `BGTaskScheduler` plus local notifications (iOS does not run exact-time jobs, so a scheduled post publishes when the system grants time or the app opens; this is a product decision)
- Checking provider model names and prices against their official documentation
- Signing (needs your Team), export compliance answer, five verification reports, App Store metadata
- Tests for the Agent engine and the Instagram publisher
