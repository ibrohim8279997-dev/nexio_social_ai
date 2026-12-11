# Stage 5: real-device end-to-end

**Not run.** No physical iPhone or iPad was available, so nothing in this stage is marked passed.
What was checked on the Simulator is listed so the next person knows what still has to be repeated on a device.

| Test | Result | Evidence | Issue | Fix | Retest |
| --- | --- | --- | --- | --- | --- |
| Install, launch, onboarding | Simulator only | Fresh install, splash, four onboarding steps, relaunch resumes at the saved step | - | - | Device **not run** |
| All navigation and screens | Partly, Simulator | Home, Agents, Calendar, Settings, Media Library, Security Center, interview, Content Detail opened. Video, Insights, Instagram and Data & Migration are "not available" screens | Words broke mid-way at the largest text size (fixed) | Adaptive stacks | Seen fixed |
| Local persistence | Simulator only | Data survives relaunch; database integrity ok | - | - | Device **not run** |
| API provider connection | **Not run** | No provider key was used | - | - | - |
| Agent workflow | **Not run** | Needs a provider key | - | - | - |
| Interview and brand profile | Simulator, partly | Step-by-step interview, resume, business name from onboarding appears on Home | - | - | - |
| Content planning | Simulator, partly | Created, approved and tried to schedule a post; scheduling without media was refused with a clear message. AI drafting was not run | - | - | - |
| Photo-to-video export | **Not run** | Not built | - | - | - |
| External AI video provider | **Not run** | No key | - | - | - |
| Instagram authorisation and publishing | **Not run** | Not built; needs a Meta app and a professional account | - | - | - |
| Expenses | Simulator, partly | Screens open with empty data; maths covered by tests | - | - | - |
| Backup, restore, iPhone-to-iPhone migration | **Not run** | Not built | - | - | - |
| Interrupted network and low storage | **Not run** | - | - | - | - |
| VoiceOver, Dynamic Type, dark and light | Partly | Hierarchy labels read from the Simulator; largest text size checked on Home; dark mode is the default; light mode not looked at; VoiceOver not listened to | - | - | - |
| Battery, memory, performance | **Not run** | No Instruments run | - | - | - |
