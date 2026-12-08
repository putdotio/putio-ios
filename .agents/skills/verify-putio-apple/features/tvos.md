# tvOS

A viewer signs in with a device code, browses Your Files, searches, manages
History and Trash, and plays video with the system player and Siri Remote.

## Sub-features

- `sign-in` lets a code expire, shows a new one, and signs in on approval.
  `session-recovery` restores the session on relaunch and signs out.
- `history-trash` shows History and Trash modals with empty, error, and recovery
  states.
- `settings` cycles the proxy chooser and the Trash toggle.
- `browse` sorts from the menu and recovers a failed load.
- `search` shows empty, error, and result states from system search.
- `playback-continuation` offers resume choices and continues episodes.
  `playback-controls` keeps the audio track while subtitles and speed change.
  `playback-conversion` waits for conversion. `playback-direct-play` plays
  through the direct-play engine with put.io controls. `audio` shows Now
  Playing, the sleep timer, and the mini player. `audio-background` keeps audio
  playing in the background until it stops.
- `home-feed` feeds Continue playing from playback. `home-cards` resumes and
  removes cards, opens and unpins pins, and clears the cards on sign-out.
- `inactive-owner` and `inactive-family` show the notices on Home, Account, and
  a refused video, and clear them after renewal. `active-account` shows nothing
  to an active account.

## How to get to it (user POV)

- Launch signed out: the activation code screen.
- Home sections: Your Files, Search, History (while it is on), and Account,
  which leads to the proxy chooser and Trash (while it is on).
- A video row opens the system player.

## Driving it with the harness

Preconditions:

- Seeded `device-sign-in` fixtures. The journey needs no account or network.

- **Whole journey.** Run
  `mise run harness -- journey --platform tvos --scenario device-sign-in`. It
  runs every tvOS test in
  [TVJourneyContract](../../../../Tools/PutioHarness/Sources/PutioHarnessKit/Models.swift)
  and keeps their screenshots under `build/proof/<run-id>/tvos/`.
- **One sub-feature.** Add `--only <step>[,<step>...]` with the step names
  above.

## Gotchas

- Simulator `proof` shows a seeded activation code. A paired Apple TV
  `proof` requests a real one from put.io, which limits code requests per IP.
- Remote input is simulated. Use a [paired Apple TV](../references/apple-tv-device.md)
  for hardware evidence.
