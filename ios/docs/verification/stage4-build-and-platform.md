# Stage 4: build and platform validation

| Test | Result | Evidence | Issue | Fix | Retest |
| --- | --- | --- | --- | --- | --- |
| Archive / release configuration | Passed (unsigned) | `xcodebuild archive … -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO` finished with `** ARCHIVE SUCCEEDED **`; archive is 29 MB, binary is arm64 | A signed archive was not made | - | Needs a Team |
| Deployment target and versions | Passed | Archived `Info.plist`: `MinimumOSVersion` 17.0, `CFBundleIdentifier` com.nexiolab.socialai, version 1.0 (1), `UIDeviceFamily` iPhone and iPad, `DTPlatformName` iphoneos | none | - | - |
| App icon | Passed | `AppIcon60x60@2x.png` and `AppIcon76x76@2x~ipad.png` in the archive; 1024 px source has no alpha and square corners (corners were pre-rounded and were filled) | none | - | - |
| Launch assets | Passed | `UILaunchScreen` with background colour `LaunchBackground` is in the archived `Info.plist`; the dark launch colour was seen on the Simulator | The system launch screen used to be white | `App/Info.plist` fragment with the dark colour | Seen on the Simulator |
| Privacy manifest bundled | Passed | `PrivacyInfo.xcprivacy` in the archive | none | - | - |
| Signing and entitlements | **Blocked** | `DEVELOPMENT_TEAM` is empty, signing style Automatic, no entitlements file | Needs the owner's Apple Developer Team | - | - |
| Provisioning | **Blocked** | Depends on the Team | - | - | - |
| Xcode "Validate App" | **Not run** | Needs a signed archive | - | - | - |
| Export compliance (`ITSAppUsesNonExemptEncryption`) | **Open decision** | Key not set. The app uses HTTPS, the Keychain and CryptoKit (AES-GCM, PBKDF2, SHA-256, HMAC). Whether the backup encryption counts as exempt is the owner's legal answer | Not guessed | - | - |
| TestFlight readiness | **Not ready** | See blockers | - | - | - |
| App Store privacy metadata | **Not ready** | Manifest exists; questionnaire, privacy policy URL, screenshots, description not prepared | - | - | - |

## Blockers for TestFlight
1. Apple Team and signing.
2. Export compliance answer.
3. Privacy policy URL and App Store privacy questionnaire.
4. Every screen exists, but none has been walked through on a physical device; the transfer radio needs two.
