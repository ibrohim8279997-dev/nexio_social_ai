# Verification reports

Five stages from the master prompt. Each report lists the test, the result, the evidence, any issue found, the fix, and the retest.
A test is marked passed only when it was run; anything not run is marked **not run** or **blocked**, with the reason.

Run on 12.11.2026, Xcode with the iOS 27.2 Simulator (iPhone 18 Pro, iPad Pro 13-inch). No physical device was available.

| Stage | Topic | Passed | Issues found and fixed | Not run or blocked |
| --- | --- | --- | --- | --- |
| [1](stage1-code-and-dependencies.md) | Code and dependency audit | 9 | 4 | vulnerability database lookup |
| [2](stage2-privacy-and-permissions.md) | Privacy and permissions | 6 | 0 | App Store validation, data-collection answers |
| [3](stage3-api-storage-backup.md) | API, storage, backup, migration | 15 | 4 | Multipeer radio and camera scan, restore and Instagram on a device |
| [4](stage4-build-and-platform.md) | Build and platform | 5 | 1 | signing, provisioning, validation, TestFlight |
| [5](stage5-device-end-to-end.md) | Real-device end to end | 0 | 0 | everything on a physical device |

A critical issue blocks release until fixed and retested. Open blockers are listed at the end of each report.
