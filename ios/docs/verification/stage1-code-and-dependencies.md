# Stage 1: code and dependency audit

| Test | Result | Evidence | Issue | Fix | Retest |
| --- | --- | --- | --- | --- | --- |
| Build warnings and errors | Passed, one informational item left | Xcode Issue Navigator: 0 warnings from the code after the fixes below; one project-level item remains, Xcode's own "Update to recommended settings" (left for the owner to accept) | At the start of this round there were 23 warnings: 9 unused `write` results in `NexioStore/Repositories.swift`, 8 in test files, 5 "missing dependency" on the test target, 1 "update to recommended settings" | `_ =` on the discarded results; test fixes; `SWIFT_ENABLE_EXPLICIT_MODULES = NO` on the test target (adding the packages as dependencies made classes load twice, so that was undone) | Navigator shows only the "recommended settings" item |
| Static analysis | Passed | `xcodebuild analyze` finished with `** ANALYZE SUCCEEDED **`, no findings (log: /tmp/verify/analyze.log) | none | - | - |
| Hardcoded secrets | Passed | Search for `sk-…`, `AKIA…`, `AIza…`, `ghp_…`, `xox…-`, private-key headers in `Sources`, `App`, tests: no match | none | - | - |
| Debug-only code | Passed | No `#if DEBUG`, `print(`, `NSLog`, `debugPrint`, `dump(` in `Sources` or `App`; no `try!` outside regex setup | none | - | - |
| Certificate validation and ATS | Passed | No `serverTrust`, `didReceive challenge`, `NSAllowsArbitraryLoads`, `URLCredential(trust:)`; no `http://` literals | none | - | - |
| Dependency licences | Passed | One dependency: GRDB.swift 7.12.0 (`Package.resolved`), MIT licence, Copyright Gwendal Roué | none | - | - |
| Concurrency issues | Passed | Package builds in Swift 6 language mode (strict concurrency). 72 tests run under Thread Sanitizer: all passed, no data-race report | none | - | - |
| Memory issues | Passed | 72 tests run under Address Sanitizer and Undefined Behaviour Sanitizer: all passed, no report | none | - | - |
| Clean build runs the tests | Passed after fix | First run from an empty DerivedData failed with a linker error: the test bundle links against the app executable and nothing told Xcode to build the app first | **Defect.** Tests only passed when an earlier build already existed | Added the app target as a dependency of `NexioSocialAITests` | Fresh DerivedData: `** TEST SUCCEEDED **`, 72 tests |
| Bugs found by the tests | Fixed | `NexioDatabase.inMemory()` never worked (WAL cannot use `:memory:`); `PathValidator.resolve` accepted a path through a symlink that leads outside the folder | Both real | Temporary-file database; resolve the deepest existing part of the path | Tests pass |
| Dependency vulnerability lookup | **Not run** | No advisory database was queried | - | - | - |

## Open
- Vulnerability lookup for GRDB 7.12.0 against an advisory source.
- Agent engine and Instagram publisher have no tests (see the status report).
