# Journeys

## iOS files-browser journey

```bash
mise run harness -- journey --platform ios --scenario files-browser
mise run harness -- journey --platform ios --scenario files-browser --only file-actions,history
mise run harness -- journey --platform ios --scenario files-browser --only walk
mise run harness -- journey --platform ios --scenario files-browser --simulators 2
```

The [verify](../../../../scripts/verify.sh) `journeys` lane runs it.

[BrowserJourneyContract](../../../../Tools/PutioHarness/Sources/PutioHarnessKit/Models.swift)
owns the run: an ordered `preflights` table (name, XCUITest, required
screenshots, time allowance), then the recorded walk `testRunnableAlphaLoop`.
The [UI tests](../../../../Tests/iOSUITests/Sources) own the assertions.

- Each preflight is its own `xcodebuild test-without-building` call, on a
  fresh install. `--simulators N` (1–4, default 1) splits the preflights
  across N simulators; the walk runs after them. Use 2 only when the host's
  load is under 8 and no other lane runs a heavy job there. Journeys select their UI tests from the
  [PutioJourneys](../../../../Tests/PutioJourneys.xctestplan) and
  [PutioTVJourneys](../../../../Tests/PutioTVJourneys.xctestplan) plans, so ⌘U
  on the scheme leaves them out.
- Every selected preflight runs, even after one fails. The journey then names
  every failed preflight and skips the walk.
- `--only` takes preflight names from the table, plus `walk` for the recorded
  walk. It runs only the checks it names, and its manifest names them. Use it
  to prove one area, iterate on one feature, or loop a flaky check.
- The walk records sign-in, playback, and sign-out. The recording is trimmed
  around screenshot-matched landmarks, without setup and teardown.

What is real and what is a fixture:

- HTTP responses and OAuth input come from
  [HarnessSeededAPI](../../../../Apps/Shared/Sources/Harness/HarnessSeededAPI.swift).
  Some responses are delayed on purpose; the delays sit beside their routes.
- Session transitions, navigation, and AVFoundation playback are real. The
  [loopback server](../../../../Tools/PutioHarness/Sources/PutioHarnessKit/HarnessMediaServer.swift)
  serves the media.
- Cast uses a [stub receiver](../../../../Apps/iOS/Sources/Harness/ChromecastHarness.swift).
- Only a launch with `--putio-harness-analytics-prompt` meets the product
  analytics prompt; other launches, live and Release ones included, skip it.
- Accessibility preflights run at the largest Dynamic Type size, which the app
  caps at XX Large. They turn on Reduce Motion in the simulator's Settings and
  restore it afterward.

### Waits

Wait with [`appears(within:)`, `disappears(within:)`, and `becomesHittable(within:)`](../../../../Tests/iOSUITests/Sources/XCUIElement+Wait.swift).
XCTest's existence waits sleep a full second before they first look.
`appears` also waits until the element stops moving, so a tap lands where the
element is. Wait on the state the user waits on, such as a toast going away or a
title changing, never on a fixed sleep.

### Diagnose a failed preflight

The failed preflight's bundle stays at
`build/proof/<run-id>/ios/.<preflight>.xcresult`.

1. Read the failure and the step log:
   `xcrun xcresulttool get test-results tests --path <bundle> --compact`, then
   `xcrun xcresulttool get test-results activities --path <bundle> --test-id '<Class>/<test>()' --compact`.
   Each activity has a start time; compare the failing step with the steps
   before it.
2. Export the screen recording, UI snapshots, and element debug descriptions:
   `xcrun xcresulttool export attachments --path <bundle> --output-path <dir>`.
   `manifest.json` maps each file to its name and timestamp.
3. Extract frames around the failure with `ffmpeg -ss <seconds> -i <recording> -frames:v 1 <png>`.
   The recording starts at the "Start Test" activity. A failed preflight also
   tries to save audio error domains and codes in `.<preflight>.audio.log`.
4. Before you call a failure a flake, look for something in the app that changed
   at that moment, such as a toast hiding, a refresh landing, or a sheet
   animating. Write a repro test that sweeps the tap time across that moment,
   and fix the cause in the app or the test.
5. Loop the preflight with `--only <name>` and a new `--run-id` until it passes
   every run, one run at a time.

## Boards

```bash
mise run harness -- journey --platform ios --boards rd-ios-02-folder,rd-ios-12-ipad-split
```

[BoardCaptureContract](../../../../Tools/PutioHarness/Sources/PutioHarnessKit/Models.swift)
maps each board id to its device and to a test in
[BoardCaptureTests](../../../../Tests/iOSUITests/Sources/BoardCaptureTests.swift).
A board state needs one row there and one seeded test step.

- `gallery-<page>` and `gallery-<page>-ipad` capture one component gallery
  page on each device.
- Captures go to `build/proof/<run-id>/ios/<device>/<board-id>.png`. The
  manifest lists each board with its device type, point size and digest.
- iPhone, iPad, and Duo boards each get their own simulator. The test sets the
  orientation the board uses.
- `--device <iphone|ipad|duo-folded|duo-open>` captures the listed boards on
  that device instead of the one their row names.
- `--orientation <portrait|landscape>` holds every listed board in that
  orientation from launch, overriding the pose its test asks for, and names
  the capture `<board-id>-<orientation>.png`. A board whose test rotates the
  device mid-test fails with no capture when its window lands in the other
  pose. The run refuses open iPhone Duo boards, which never rotate, and
  landscape for folded iPhone Duo boards, which need a compact width.
- The harness boots every Simulator in Full Screen Apps mode, so iPad captures
  carry no window resize grabber.
- `duo-folded` runs on the iPhone Duo runtime, on its outer display. The test
  fails unless the window reports compact width under 600 pt.
- `duo-open` unfolds the Duo after boot with
  [a guest tool](../../../../Tools/PutioHarness/Guest/DuoPosture.m) that sends
  Device Hub's private posture event: the hinge at 180 degrees, held like a
  book. The test never rotates it and fails unless the window has the open
  landscape size with regular width and height. If the open step fails after a
  Simulator runtime update, the event format changed.
- Duo board tests get the same tool in `PUTIO_DUO_POSTURE_TOOL` and fold or
  unfold mid-test with `fold()` and `unfold()`.
- The run fails on an id with no table row, and when any board produces no
  capture.
- Downloads boards launch with `--putio-harness-downloads <fixture>`; the
  fixtures live in
  [HarnessDownloadsFixture](../../../../Apps/iOS/Sources/Harness/HarnessDownloadsFixture.swift).
  Add `--putio-harness-offline-writes-fail` for a failed removal and
  `--putio-harness-notifications-denied` for the notifications-off row.
- Captures use the seeded fixtures, never the live account. Compare them with
  their boards yourself; the run proves only that the state was reached.
- Redesign pull requests list each capture in the board table the
  [redesign proof](../../../../CONTRIBUTING.md#redesign-proof) rules describe.
- `--xxl` adds one capture per screen at the XX Large text cap, taken on the
  screen's base board and named `<board-id>-xxl.png`. The run sets the
  simulator's text size and restores it afterwards, also on failure or
  interruption. The capture fails when the accessibility audit reports clipped
  text, except file names cut in the middle and text with an emoji, which the
  audit flags even when it fits. It also accepts the iPad sign-out popover's
  remove action on `rd-ios-ses-24-ipad-sign-out`, a stock clip. Check those in
  the capture yourself.

### tvOS boards

```bash
mise run harness -- journey --platform tvos --boards rd-tvos-files-01-root,rd-tvos-acc-13-storage-full
```

[TVBoardCaptureContract](../../../../Tools/PutioHarness/Sources/PutioHarnessKit/Models.swift)
maps each test in the `*BoardCaptureTests` classes under
[tvOSUITests](../../../../Tests/tvOSUITests/Sources) to the `rd-tvos-*` boards
it attaches. A new board state needs its id on a row there and a screenshot
attachment named with the id.

- One test attaches several boards. The run executes each needed test once and
  exports only the listed boards.
- Captures go to `build/proof/<run-id>/tvos/<board-id>.png`. The manifest lists
  each board with its device type and digest.
- The run fails on an id with no table row. A failed test costs every listed
  board it attaches.
- `--device`, `--orientation`, and `--xxl` are iOS only; the run refuses them.

## tvOS

```bash
mise run harness -- journey --platform tvos --scenario device-sign-in
mise run harness -- journey --platform tvos --scenario device-sign-in --only history-trash
```

[TVJourneyContract](../../../../Tools/PutioHarness/Sources/PutioHarnessKit/Models.swift)
owns the steps, in order, and their screenshots. `--only` takes step names
from its table. Siri Remote input is simulated. HTTP responses
are fixtures; device-code polling, the keychain, and the UI run in the app.

- [DeviceSignInJourneyTests](../../../../Tests/tvOSUITests/Sources/DeviceSignInJourneyTests.swift):
  code expiry, approval, restored sign-in, and sign-out.
- [AccountHistoryTrashJourneyTests](../../../../Tests/tvOSUITests/Sources/AccountHistoryTrashJourneyTests.swift):
  Home, History, Account, and Trash, with empty, error, and recovery states.
- [FilesSearchJourneyTests](../../../../Tests/tvOSUITests/Sources/FilesSearchJourneyTests.swift):
  Your Files, sort, and Search.
- [PlaybackJourneyTests](../../../../Tests/tvOSUITests/Sources/PlaybackJourneyTests.swift):
  the system player, resume, episodes, subtitles, speed, and conversion, with
  media from the loopback server.
