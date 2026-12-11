# Stage 2: iOS privacy and permissions

| Test | Result | Evidence | Issue | Fix | Retest |
| --- | --- | --- | --- | --- | --- |
| Info.plist usage descriptions | Passed on the source, archive re-check needed | `NSPhotoLibraryAddUsageDescription` (Save to Photos), `NSLocalNetworkUsageDescription` + `NSBonjourServices` and `NSCameraUsageDescription` (phone-to-phone transfer). Each prompt appears only when the feature is used. No microphone, location or contacts keys. The earlier archive predates the transfer keys and was not rebuilt | The earlier 'no keys' result no longer holds | Keys added with the features | Re-archive and re-read the archived `Info.plist` |
| Photos access | Passed | `PHPhotoLibrary.authorizationStatus` shown in Security Center reads "Not requested (system picker used)" on a fresh install | none | - | - |
| Notifications | Passed | Permission is requested only when the Settings switch is turned on, after the reason is shown; verified in code and in Settings | none | - | - |
| Local network and Bluetooth | Passed (not used) | Multipeer transfer is not built, so no local-network or Bluetooth permission or Bonjour key exists | none | - | When Multipeer is added, `NSLocalNetworkUsageDescription` and `NSBonjourServices` are required |
| Privacy manifest | Passed | `PrivacyInfo.xcprivacy` is inside the archived app and lints with `plutil` (OK): no tracking, no tracking domains, UserDefaults CA92.1, disk space 85F4.1, file timestamp C617.1. GRDB's own `PrivacyInfo.xcprivacy` is in `GRDB_GRDB.bundle` | none | - | - |
| Launch and onboarding permission behaviour | Passed | Onboarding walked through on the Simulator: no system permission prompt appeared at any step | none | - | - |
| Data-collection disclosures (App Store privacy answers) | **Open decision** | The manifest lists no collected data types | User content and business details are sent to the AI provider the owner configures. Whether that counts as "data collected" in the App Store questionnaire is the owner's call | - | - |
| App Store guideline review | **Reviewed, risks listed** | See below | See below | - | - |
| Manifest reason codes accepted by App Store validation | **Not run** | Needs an upload | - | - | - |

## Guideline notes
- **Placeholder screens (guideline 2.1 / 4.2):** Video Studio, Insights, Instagram Manager and Backup & Restore now exist. Device-to-device migration (Multipeer + QR) is built and reachable from Backup & Restore. Check every screen on a device before submission.
- **Sharing data with third-party AI (guideline 5.1.1 / 5.1.2):** the app discloses in onboarding and asks before paid runs (when that Settings option is on). Apple expects clear disclosure and permission before personal data goes to a third-party AI service; consider one explicit consent screen before the first agent run.
- **Privacy policy URL and data deletion/export:** not provided yet; required before public distribution.
- **No tracking, no ads, no account creation:** nothing here triggers App Tracking Transparency or account-deletion rules.
- No claim of "Apple certified" or "guaranteed secure" appears anywhere in the app.
