# Runtime-proof HLS media

`runtime-proof-000.ts` is a static 590-second clip of the generated video poster
([`previews/runtime-proof-poster.jpg`](../previews/runtime-proof-poster.jpg)). It
contains no third-party content.

It is 854×480, 1 fps H.264 with one keyframe, encoded and then remuxed into a
single HLS segment:

```sh
ffmpeg -loop 1 -framerate 1 -i runtime-proof-poster.jpg -t 590 \
  -vf "scale=854:480,format=yuv420p" -c:v libx264 -profile:v high -level:v 2.2 \
  -preset veryslow -crf 23 -g 600 -keyint_min 600 -sc_threshold 0 -an poster.mp4
ffmpeg -i poster.mp4 -map 0:v:0 -c copy -f hls -hls_time 600 -hls_list_size 0 \
  -hls_segment_filename 'runtime-proof-%03d.ts' runtime-proof.m3u8
```

The 590-second duration keeps playback from ending during capture while keeping
proof deterministic. The Tuist app target copies these files only into Debug
builds; distributed builds remove the fixture directory.
