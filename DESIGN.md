# Design Principles

These rules hold for the iOS redesign on `main`. The shared design package owns
colors, type families and weights, spacing, motion, and Phosphor icons;
[package.json](package.json) pins it and the
[generated adapter](Packages/PutioCore/Sources/PutioCore/Generated/PutioTheme+Generated.swift)
carries its values. The adopted
[Apple contract](https://github.com/putdotio/putio-design/blob/v3.3.0/platforms/apple/DESIGN.md)
sets the platform rules. Change tokens through
[Contributing](CONTRIBUTING.md#design-tokens).

## iOS

- **Native first.** Every control is the stock iOS one. put.io supplies color,
  type, glyphs, and copy; Apple owns geometry, navigation, and presentation.
- **Yellow marks four things.** File glyphs, the selected tab, checkmarks, and
  the one primary button of a screen, sheet, or alert. Everything else is
  neutral. Account screens have no yellow.
- **Glass only on chrome.** The toolbar, tab bar, menus, and toast. A control
  inside the toast adds no second glass layer.
- **Tab bar.** It minimizes on scroll down, as the stock iPhone tab bar does.
  Boards draw it full; a minimized bar in a scrolled capture is not a
  difference.
- **Type.** GT America for content; Berkeley Mono for sizes, counts, and times.
  iOS owns its text sizes in
  [PutioIOSTypeScale](Packages/PutioCore/Sources/PutioCore/Components/PutioIOSTypeScale.swift):
  body 17 pt for row names, caption 13 pt for kinds and section headers, mono
  13 pt for times and sizes; empty and error states set the kaomoji at 28 pt,
  the title at 22 pt, and the message at 15 pt, which toasts share. Text stops growing at XX Large through the window override in
  [PutioApp](Apps/iOS/Sources/App/PutioApp.swift).
- **Layout follows size classes.** Compact width is one pane; regular width
  adds a detail column. No device checks.
- **Copy.** A string ships only if a design shows it. It records its Android
  string key, or `ios-only` with a reason when Android has none. A string no
  design shows blocks the change.
- **Video.** put.io controls over `AVPlayer`, not the system player screen.
  AirPlay stays the system route button.
- **Product lines.** No Transfers UI. Moving to Trash never confirms; only
  permanent delete confirms.

The 3.x app on `legacy` takes no redesign changes.

## tvOS and watchOS

The tvOS shell is a system tab bar (Home, Files, Search, History, Account), each
tab with its own stack, and the wordmark at the top left. Buttons, cards, pills,
and tabs keep the stock 1.06 lift. List rows use
[TVRowButtonStyle](Apps/tvOS/Sources/Components/TVRows.swift): a light fill with
no scale on focus, grey while their menu or alert is open (`tvRowOpen`); row text
takes its colour from the row state (`.putioRowPrimary`, `.putioRowSecondary`,
`.putioRowIcon`, `.putioRowDestructive`). Menus and alerts use the system glass. Toasts sit top right in
the tab bar row. Text roles come from
[PutioTVTypeScale](Packages/PutioCore/Sources/PutioCore/Components/PutioTVTypeScale.swift),
none under 26 pt; QR codes use
[PutioQRCodeView](Packages/PutioCore/Sources/PutioCore/Components/PutioQRCode.swift).

[tvOverscanPadding](Apps/tvOS/Sources/Components/TVLayout.swift) tops up the safe area to the
token overscan ratios; adding both in full would double the margin. Device-code
sign-in uses tabular figures and a solid surface; sign-out uses the native dialog.
Settings rows put the label left and the value right: two-state values cycle on
select, larger choices open a full-screen chooser, and there are no toggles.
Destructive actions confirm in a centered alert. File rows open on select; the
focused row's actions sit in a panel beside the list. Trash moves are
recoverable and skip the confirmation. Search uses the system keyboard from
`.searchable`, lists recent searches while the query is empty, and its results
reuse the Files rows and panel without Rename or Trash.
Videos play in the system player, which owns transport, subtitles, and audio;
put.io sets its speed list and adds Next file to the transport bar. A saved
position asks first in a centered pre-play overlay: the raw filename, a progress
preview of the focused choice, and two stacked buttons with the system focus
fill. Up Next is an AVKit content proposal: a bottom-right card over the video.

Watch interactions are counts, states, and remote control, with one action per
screen. File browsing and text entry belong on the phone.

## File row marks

Video and audio rows on iOS and tvOS show the file's played state from
`PutioPlaybackState`: the outline eye for video, the outline headphones for
audio, in the row's secondary colour. Started shows it at 55% opacity, played
at full opacity, unplayed shows nothing. VoiceOver reads "Started" or "Played".
Rows carry no progress bar, percentage, or duration.

## Feature scope

Design contracts do not authorize implementing a feature early. The owning
issues define scope for [TV browsing](https://github.com/putdotio/putio-ios/issues/141),
[TV playback](https://github.com/putdotio/putio-ios/issues/142),
[TV settings](https://github.com/putdotio/putio-ios/issues/143),
[the watch companion](https://github.com/putdotio/putio-ios/issues/154), and
[Continue Watching](https://github.com/putdotio/putio-ios/issues/152); product
rules live in the put.io Notion
[Mobile app](https://app.notion.com/p/3ded546ba2f58193a18bd3c42b4d5504) and
[Settings contract](https://app.notion.com/p/3ded546ba2f5812485d9d597fbcc1a80)
pages.

## Verification

Component and theming changes follow the
[proof table](AGENTS.md#verification-and-completion): intentional visual changes
need inspected, re-recorded baselines through the [harness](.agents/skills/verify-putio-apple/references/snapshots.md).
Off-screen snapshots cannot prove Liquid Glass; inspect materials and Dynamic
Type in the simulator.
