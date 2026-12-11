# TestFlight / archive checklist

Status as of 10.11.2026. Items marked **BLOCKER** stop an upload or review; nothing here has been run yet,
because it needs your Apple Developer account.

## Before the first archive

| Item | State |
| --- | --- |
| Signing team (`DEVELOPMENT_TEAM`) | **BLOCKER** - empty. Select your Team in *Signing & Capabilities*. |
| Bundle ID `com.nexiolab.socialai` | Set. Register it in your developer account (automatic signing does this). |
| App icon 1024 px, no alpha, square corners | Done (corners were pre-rounded and have been filled). |
| Privacy manifest `PrivacyInfo.xcprivacy` for the app | Added (UserDefaults CA92.1, disk space 85F4.1, file timestamp C617.1, no tracking, no collected-data entries) and bundled. **Your decision:** whether user content sent to the AI providers you configure counts as "data collected" in App Store privacy answers. Check the reason codes against App Store Connect validation. GRDB ships its own manifest. |
| Export compliance (`ITSAppUsesNonExemptEncryption`) | Not set. The app uses standard encryption (HTTPS, Keychain, CryptoKit AES-GCM); answer the export question in App Store Connect or set the key. |
| Info.plist usage descriptions | `NSPhotoLibraryAddUsageDescription` (Save to Photos), `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_nexio-xfer._tcp/_udp`, phone-to-phone transfer), `NSCameraUsageDescription` (QR scan). Each prompt appears only when its feature is used. `NSPhotoLibraryUsageDescription` is not needed (`PhotosPicker`). |
| Privacy policy URL, data deletion/export | Needed before public release. In-app text exists under Settings > Privacy information. |
| Version / build | `MARKETING_VERSION` 1.0, `CURRENT_PROJECT_VERSION` 1. Raise the build number for every upload. |

## Archive and upload

1. Choose the scheme `NexioSocialAI` and the destination *Any iOS Device (arm64)*.
2. *Product > Archive* (Release configuration).
3. In the Organizer: *Distribute App > App Store Connect > Upload*.
4. In App Store Connect: create the app record with the same bundle ID, fill *App Privacy* (data the app and the AI providers you call receive), wait for processing.
5. TestFlight: add internal testers first; external testers need Beta App Review.

## Before inviting testers

- Run the test scheme (`xcodebuild test ...`, see README) and a manual pass on a real iPhone: onboarding is not built yet, so start at Settings > API Manager.
- Every screen exists. Not exercised on a physical device: phone-to-phone transfer (needs two phones), restore, Instagram publishing, provider calls.
