## Change

tvOS empty and loading states sit where the boards put them, and Home cards use the board weight and layout. Related: #1492.

| Board | Device | Capture | Differences |
| ----- | ------ | ------- | ----------- |
| trash-07, files-06, home-06, srch-01, srch-07 | Apple TV | below | Kaomoji within 2 px |
| hist-06 | Apple TV | below | None |
| trash-08, files-05, hist-07 | Apple TV | below | Spinner within 12 px |
| srch-04-searching | Apple TV | below | Spinner 48 px high (keyboard) |
| home-02, home-05 | Apple TV | below | Icons (#1493) |
| ses-02-waiting | Apple TV | below | Mascot and tagline |
| pb-11-converting | Apple TV | below | No backdrop |

- New board tests capture `ses-02-waiting` and `pb-11-converting`.

## Validation

- [x] `mise run harness -- test --platform tvos`; old baselines fail on the new positions

Unverified: full `mise run verify` (CI runs it).
