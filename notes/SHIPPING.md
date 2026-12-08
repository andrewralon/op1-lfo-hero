# Shipping a new version

The things to change or check every time a build goes to the App Store. Copy the list into a
scratch plan for the release, tick it off there, and fix this file when a step turns out to be
wrong or missing.

Related, not repeated here: `HARDWARE_CHECKLIST.md` (what to try on a real device),
`RELEASE_READINESS.md` (a snapshot of the 1.1.0 release: its blockers and the reasoning),
`../ios/fastlane/README.md` (the lanes), and `../CLAUDE.md` ("Screenshots and simulator testing"
for the capture commands and the App Store slot sizes).

## The order
Build and submit from the release branch, and merge to `main` **last**. Copy is approved first,
and screenshots are taken only after the TestFlight build is verified, so they are shot once, on
the final UI.
1. Verify (section 3), then write and **get approval for the final store text** (section 4).
2. Push the release branch, then `fastlane beta` and verify the TestFlight build (section 6).
3. Screenshots and previews (section 5), taken against that build's UI.
4. `fastlane release build:<n>` (section 6).
5. Merge the PR into `main`, close the PRs it replaces, delete their branches (section 7). The
   site (`docs/`) goes live at this step.
6. Tag the release on `main`, once it is live.

## 1. Decide what is shipping
- [ ] The release branch has everything for this release and the working tree is clean. (It reaches
      `main` last, see "The order".)
- [ ] Note the open PRs that this release makes redundant; they are closed after the merge.
- [ ] Pick the version. Is the current `MARKETING_VERSION` already live? Check App Store Connect
      (and TestFlight), not the repo: tags only record releases that were tagged. A new feature is
      a minor bump, a fix-only release is a patch.

## 2. Version numbers
- [ ] `MARKETING_VERSION` in `ios/op1-lfo-hero.xcodeproj/project.pbxproj`: **every target, Debug and
      Release** (the iOS app, the iOS plug-in, the Mac app, the Mac plug-in: eight places). **iOS and
      Mac always carry the same version** (decided 2026-12-01; both went to 1.2.0 together), and an
      extension must match its app. The help sheet's version label reads it. `grep MARKETING_VERSION`
      in the project file should show one value only.
- [ ] The plug-in's `version` integer in `ios/AUExtension/Info.plist` (`major << 16 | minor << 8 |
      patch`; 1.2.0 = 66048). Both plug-ins share that file, so it follows the same version.
- [ ] Do **not** bump `CURRENT_PROJECT_VERSION`. The `beta` and `release` lanes ask App Store Connect
      for the last build and pass the next number as an xcarg, so the local value cannot drift.

## 3. Verify
- [ ] Unit tests: `cd ios && xcodebuild test -project op1-lfo-hero.xcodeproj -scheme op1-lfo-hero
      -destination 'id=<simulator-udid>' -only-testing:op1-lfo-heroTests 2>&1 | grep -E "error:|Executed .* tests"`
- [ ] Full UI tests, `-only-testing:op1-lfo-heroUITests` (slow). A "Simulator device failed to
      launch … Busy" is the known intermittent failure, not a test failure: rerun.
- [ ] A hardware pass on the iPad with the devices that changed (`HARDWARE_CHECKLIST.md`). The
      unit tests only prove the app agrees with itself, and the simulator has no MIDI and no
      Bluetooth. Anything that touches MIDI, BLE, clock or transport needs a real device.
- [ ] Anything marked "not yet on a device" in `FEATURES.md`'s Done entries for this release is
      either confirmed (and the entry updated) or called out in the release notes.
- [ ] Install the build on the iPad and the iPhone and use it for a few minutes. Layout changes
      should also be looked at on the other device class and in landscape.

## 4. Things that go stale
Check each against the release, not against memory.
- [ ] `ios/fastlane/metadata/en-US/release_notes.txt` — rewrite for this version.
- [ ] `description.txt`, `promotional_text.txt`, `subtitle.txt`, `keywords.txt` — still true? New
      devices, new parameters or new behaviour that belongs in the listing. The description
      states the minimum iOS version; compare it with the deployment target in the project.
- [ ] **Character limits.** App Store Connect rejects over-length text only when you submit, so count
      first. Run `cd ios/fastlane/metadata/en-US && wc -m name.txt subtitle.txt promotional_text.txt
      keywords.txt description.txt release_notes.txt` (a trailing newline counts as one).

      | File | Limit | At 1.1.0 |
      |---|---|---|
      | `name.txt` | 30 | 13 |
      | `subtitle.txt` | 30 | 27 |
      | `promotional_text.txt` | 170 | 152 |
      | `keywords.txt` (commas count) | 100 | 95 |
      | `description.txt` | 4000 | 1793 (1.1.1 draft) |
      | `release_notes.txt` ("What's New") | 4000 | 616 (1.1.1 draft) |

      Apple's limits, from memory of App Store Connect; fix the table if it ever disagrees.
- [ ] `notes/CHANGELOG.md` — add this version's entry (fuller than the store text; mark anything not
      yet seen on a device), and put the date on it once it is live.
- [ ] The site (`docs/`): the "what's new" section of `docs/index.html`, the setup sections, and
      `docs/support.html` troubleshooting if a status string or a setting changed. GitHub Pages
      builds from `main`, so it goes live when the PR merges, which may be before the App Store
      version does.
- [ ] `NSBluetoothAlwaysUsageDescription` (in `project.pbxproj`, two places) and
      `ios/PrivacyInfo.xcprivacy` — still accurate for what the app now does.
- [ ] In-app help copy and the tutorial (`HelpCopy` in `ContentView.swift`), if controls changed.
- [ ] `CLAUDE.md` — the identifier list, device table and rules, if they changed.

## 5. Screenshots and previews
Only when the visible UI changed enough to matter. **Do this after the final text is approved and
the TestFlight build is verified**, never earlier: any later UI fix would mean taking them again. App Store Connect needs a set for each slot, and
filling one slot does not fill the others. See `CLAUDE.md` for the simulators, sizes and the
file-name rules.
- [ ] `ios/fastlane/capture_screenshots.sh`, then **look at every image** in `/tmp/claude-ss/`.
- [ ] `cd ios && fastlane upload_media overwrite:false`.
- [ ] Never pass `overwrite_preview_videos` unless every device set's preview is being replaced: it
      deletes them all and Apple reprocesses for up to 24 hours.
- [ ] After a preview upload, pick the poster frame in App Store Connect once it finishes processing.

## 6. Build, test, submit
Fastlane reads its App Store Connect key from `ios/fastlane/.env`. That file is gitignored, so a
git worktree does not have it: load it from the main checkout without printing it
(`set -a; . <main checkout>/ios/fastlane/.env; set +a`) rather than copying the secret around.
1. `cd ios && fastlane whatif` previews the commit list the TestFlight notes will carry;
   `fastlane beta` builds, uploads to TestFlight and tags `beta/<build>`.
2. Install the TestFlight build on the iPad and iPhone and run the hardware checks on **that**
   build, not on a debug one.
3. `fastlane release build:<build>` — submits the build that was just tested, with the metadata
   in `fastlane/metadata`. It has `automatic_release: true`, so **it goes live the moment Apple
   approves it**. Turn that off in the lane (or in App Store Connect) if the release should wait.
   Plain `fastlane release` builds a new build number first.
- [ ] In App Store Connect, check the version page before and after: build selected, release notes,
      screenshots in every slot, and nothing left in "Prepare for Submission" or "Rejected".

## 7. Merge, then after it is live
- [ ] **After** the build is submitted (section 6): merge the PR into `main`, close the PRs it made
      redundant and delete their branches (local and remote), pull `main`, confirm the help
      screen's version label, and re-run the unit tests on `main`. The site goes live on this merge.
- [ ] Tag the release commit on `main` once the release is live: `git tag v<marketing-version> && git push --tags`.
- [ ] Close the issues the release resolved, and move finished items under `## Done` in `FEATURES.md`.
- [ ] Update `RELEASE_READINESS.md`, or replace it with the next release's snapshot if one was written.
- [ ] Clean up what the release left around: local build folders, test simulators, merged branches.

## 8. Mac app and plug-in
The Mac app (`OP1LFOHeroMac`, the container for the Logic plug-in) shares the iOS app's App Store
record: same bundle ID, one purchase (universal purchase). App Store Connect keeps a separate
macOS version, build numbers, TestFlight builds, screenshots, description and review, but the
**version number is always the same as iOS's** (section 2): when one platform ships, the other
ships the same version, even with no changes of its own. `CLAUDE.md` ("Audio Unit plug-in") has the build, `auval` and Logic details.

### Once, before the first Mac release
- [x] Developer portal: register the iOS extension's App ID `com.andrewralon.op1-lfo-hero.au`, then
      `cd ios && fastlane ios certs` (not read-only) so `match` creates its profiles. **The next iOS
      release needs this too**: the iOS app now embeds the extension, and `fastlane ios beta` runs
      `match` read-only. (The Mac targets sign automatically; Xcode creates their profiles.)
      Done 2026-12-01: registered through the App Store Connect API (platform universal, no
      capabilities), and the `.au` development and App Store profiles are in match.
- [x] App Store Connect → the app → add the **macOS** platform to the existing record.
      Done 2026-12-02 through the API (`Spaceship::ConnectAPI.post_app_store_version`, platform
      `MAC_OS`, `versionString` 1.2.0): it shows as "Prepare for Submission", invisible to customers
      until submitted, approved and released. (Spaceship's `App` has no `create_version!`.)
- [x] Pricing and Availability: turn off "iPhone and iPad apps on Apple silicon Macs", so a Mac
      never gets the iPad build (a second copy of the same plug-in codes) next to the Mac one.
      Done 2026-12-05.
- [ ] Decide whether the iOS plug-in ships in the next iOS release. It is in the iOS app on this
      branch but untested on the iPad (`notes/PLANS.md` 2.7, 3.1, 3.3).

### Every Mac release
- [ ] The version numbers in section 2 (all targets, the same as iOS, plus the plug-in's `version`
      integer). The build number comes from the lane, as on iOS.
- [ ] Nothing frozen changed: component codes, parameter addresses and identifiers, preset order
      (`CLAUDE.md`, "Frozen at the first public release"). If a value's meaning changed, it has a
      migration in `fullState`.
- [ ] Unit tests (same command as section 3; the kernel and render-core tests cover the plug-in).
- [ ] `auval -v aumi olfh Arln` passes on a Release build.
- [ ] `fastlane mac beta`, install the TestFlight build, quit and reopen Logic, and run the plug-in
      with a real device: the screenshot preset moves p1/p2/p3, save and reopen a project, automate
      a parameter, switch the device. App Store signing is not the debug signing that was tested
      before, so this is not optional.
- [ ] Mac App Store screenshots (16:10: 1280×800, 1440×900, 2560×1600 or 2880×1800): Logic with
      the plug-in open on an External Instrument strip. `--panel-snapshot --size` makes panel-only
      shots for detail.
- [ ] macOS "What's New", description and keywords in App Store Connect (separate from the iOS
      ones), and the reviewer notes below.
- [ ] Submit the Mac version in App Store Connect.
- [ ] The site: say the app store listing covers the mac, in `docs/index.html`.

### Reviewer notes
The current ones are in `ios/fastlane/metadata_mac/review_information/notes.txt` (and the iOS ones
in `metadata/review_information/notes.txt`), gitignored with the contact details; `fastlane mac
metadata` uploads them. 1.2.0 leads with the full app. The first draft, for a Mac app that was only
the plug-in's installer (App Review may reject a Mac app that looks like an installer for something
else, so say plainly where the functionality is):

> op1 lfo hero for Mac is an Audio Unit MIDI effect for Logic Pro. The app installs it and explains
> how to use it. To see it without any hardware: open the app and click "preview the plug-in's
> panel" (it runs the real LFO engine at 130 bpm). In Logic Pro: create a software instrument
> track, add MIDI FX → Audio Units → andrew ralon → op1 lfo hero, and press play; the waveform and
> values in the plug-in's window move. The MIDI it generates is meant for a Teenage Engineering
> OP-1 Field, TX-6 or TP-7 connected by USB, through Logic's External Instrument; the device is
> not needed to see the plug-in run.

## 9. Ableton Live plug-in (VST3)

Not part of the App Store record: the Mac App Store cannot install into the plug-in folders, so this ships as a
separate download (a notarized disk image). It carries **the same version number as the apps** (section 2), with
nothing to bump: `ios/VST3/CMakeLists.txt` reads `MARKETING_VERSION` from the Xcode project and stops if the targets
disagree. `CLAUDE.md` ("Ableton Live plug-in") has the layout, the frozen items and the traps.

### Once, before the first release
- [ ] Decide how it is released (`notes/PLANS.md` V7): free or paid, where the image is hosted and sold, the
      name. **Nothing is announced or linked until this is decided.**
- [ ] Freeze: the VST3 class ids, `com.andrewralon.op1-lfo-hero.vst3`, the parameter ids and the state format.
      After the first release a change breaks every saved Live set.
- [ ] Try the TX-6 and TP-7 in Live (only the OP-1 over USB-C has been tried).
- [ ] Merge `feature/render-core-neutral-events` (the engine and panel changes the plug-in rests on; the
      Logic plug-in was re-checked after them) and then the plug-in branch.

### Every release
- [ ] `cd ios/VST3 && (set -a; source ../fastlane/.env; set +a; ./package.sh)` (the App Store Connect key,
      loaded in a subshell): it builds, runs Steinberg's validator (expect 47 passed), signs with
      Developer ID and the hardened runtime, makes the image, notarizes and staples it. The output line
      must say `source=Notarized Developer ID`.
- [ ] Open the image on a clean user (or at least not the dev machine's linked copy): install, rescan in Live,
      add it to a MIDI track, press play, check an OP-1's MIDI monitor, save and reopen a set.
- [ ] Unlink the dev copy first if testing the real install: `~/Library/Audio/Plug-Ins/VST3/op1 lfo hero.vst3`
      is a symlink into the build folder on the dev machine, and two copies of one class id confuse Live.
- [ ] `docs/live.html` says what the release does; link it from `docs/index.html` only now.
- [ ] Attach the image to the GitHub release; write the version, and what is not tested (TX-6, TP-7), in the notes.
- [ ] Tag the commit. The retake of the Mac app's screenshots is a separate item: its panel preview now says
      "stopped" instead of "stopped: press play in your host".
