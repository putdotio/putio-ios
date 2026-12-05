# Runtime-proof preview media

Every fixture except the poster is generated in-repo and contains no
third-party content.

- `runtime-proof-poster.jpg` is frame 20 of `../direct-hls/runtime-proof-000.ts`:
  Big Buck Bunny, © 2008 Blender Foundation, licensed under Creative Commons
  Attribution 3.0 (<https://archive.org/details/BigBuckBunny>). Videos show it
  as their poster:

  ```sh
  ffmpeg -threads 1 -i runtime-proof-000.ts -vf "select=eq(n\,20)" -frames:v 1 -update 1 poster.png
  sips -s format jpeg -s formatOptions 85 poster.png --out runtime-proof-poster.jpg
  ```

- `runtime-proof-image.png` is a 640×400 RGB PNG of four solid quadrants
  written with the Python standard library (`zlib` + `struct`).
- `runtime-proof-document.pdf` is a hand-assembled twelve-page PDF 1.4 file
  with filled rectangles and one line of Helvetica text per page.
- `runtime-proof-subtitles.srt` is three hand-written SubRip cues.
- `runtime-proof-long.srt` is about 312 kB of numbered SubRip cues that cycle
  three lines, so a preview stops at 250 kB partway through.

The Tuist app target copies these files only into Debug builds; the harness
media server serves them to the seeded scenario in place of put.io downloads.
