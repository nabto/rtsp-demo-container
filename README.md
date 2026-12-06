# RTSP demo server

A container that serves test camera streams over RTSP, for trying out and
measuring RTSP clients such as recorders (NVRs) and devices that forward RTSP
to WebRTC. Each channel is a GStreamer test pattern with a label with the
channel number and codec, and a silent PCMU audio track. By default it serves
16 channels: 8 in H.264 and 8 in H.265.

By default each channel's video is encoded once, when the container starts, as
a clip of about 10 s, and then replayed in an endless loop. That keeps 16
streams of either codec in real time with almost no CPU. Live encoding of every
frame is still available with `SOURCE=live` (see [Replay and live
encoding](#replay-and-live-encoding)).

GStreamer (`x264enc`, `x265enc`) does the encoding and `rtsp-streams`, a small
RTSP server built from `rtsp-streams.c` in this repository, serves the
streams. `run-stream.sh` is the entry point: it reads the settings, encodes the
clips, builds one GStreamer pipeline per channel and starts the server.

## Build

```
docker build -t rtsp-demo-server .
```

## Run

```
# mixed: odd channels H.264, even channels H.265 (the default)
docker run --rm -it -p 8554:8554 rtsp-demo-server

# H.264 only
docker run --rm -it -p 8554:8554 -e CODECS=h264 rtsp-demo-server

# H.265 only
docker run --rm -it -p 8554:8554 -e CODECS=h265 rtsp-demo-server
```

- Run time: `-e CODECS=...` picks the mode for that container.
- Build time: `docker build --build-arg CODECS=h265 -t rtsp-demo-server .` changes the image's default, which `-e CODECS` still overrides.

The container encodes its clips before it answers RTSP requests: about 30 s
for the default 16 channels in mixed mode on an Apple Silicon Mac (see the
table below). It logs `rtsp-streams: listening` when it is ready. Stop it with
Ctrl-C or `docker stop`. The startup log lists every channel with its URL and
codec.

## Stream URLs

Channel `n` (1 to `STREAMS`) is served at

```
rtsp://<host>:8554/live/1/<n>
```

With `CODECS=mixed` (the default) odd channels are H.264 and even channels are
H.265:

| Channel | URL                | Codec |
|---------|--------------------|-------|
| 1       | `/live/1/1`        | H.264 |
| 2       | `/live/1/2`        | H.265 |
| 3       | `/live/1/3`        | H.264 |
| ...     | ...                | ...   |
| 16      | `/live/1/16`       | H.265 |

So an even number of channels N gives N/2 of each codec, an odd number gives
one more H.264 channel than H.265, and a client that uses only the first k
channels also gets an even split (within one).

## Settings

All settings are environment variables, passed with `docker run -e NAME=value`.
Their defaults are in one block at the top of `run-stream.sh`.

| Setting             | Default    | Meaning                                              |
|---------------------|------------|------------------------------------------------------|
| `STREAMS`           | `16`       | Number of channels                                   |
| `CODECS`            | `mixed`    | `mixed` (odd H.264, even H.265), `h264` or `h265`; image default set by `--build-arg CODECS` |
| `SOURCE`            | `encoded`  | `encoded` (replay a clip encoded at start) or `live` (encode every frame) |
| `LOOP_SECONDS`      | `10`       | Clip length for `SOURCE=encoded`, rounded up to whole keyframe intervals |
| `WIDTH`             | `1280`     | Picture width in pixels                              |
| `HEIGHT`            | `720`      | Picture height in pixels                             |
| `FRAMERATE`         | `25`       | Frames per second                                    |
| `BITRATE_KBPS`      | `1000`     | Target bitrate per channel (constant for H.264)      |
| `KEYFRAME_INTERVAL` | `50`       | Frames between keyframes (50 is 2 s at 25 fps)       |
| `AUTH`              | `none`     | `none` or `digest`                                   |
| `RTSP_USER`         | `user`     | Digest user name                                     |
| `RTSP_PASSWORD`     | `password` | Digest password                                      |
| `PORT`              | `8554`     | RTSP port inside the container                       |

H.264 is Baseline profile without B-frames. H.265 is Main profile. Both
repeat their parameter sets with every keyframe, so a client can join at any
time.

Examples:

```
# 8 channels at 2880x1620 and 2 Mbit/s each
docker run --rm -it -p 8554:8554 -e STREAMS=8 -e WIDTH=2880 -e HEIGHT=1620 \
    -e BITRATE_KBPS=2000 rtsp-demo-server

# digest authentication
docker run --rm -it -p 8554:8554 -e AUTH=digest -e RTSP_USER=bench \
    -e RTSP_PASSWORD=secret rtsp-demo-server
```

## Replay and live encoding

With `SOURCE=encoded` (the default) `run-stream.sh` encodes one clip per
channel when the container starts, with the settings of that start, so every
setting works as before and a changed setting only needs a restart. The clip
is `LOOP_SECONDS` rounded up to a whole number of keyframe intervals (250
frames, 10 s, at the defaults) and starts with a keyframe. The server reads it
in an endless loop and gives every frame a fresh time stamp (frame n at n /
`FRAMERATE`), so the RTP time stamps and sequence numbers run on across the
loop point, the frame rate stays steady and the keyframe interval is the same
across the wrap. Each keyframe carries its parameter sets. The audio track is
generated live and simply continues.

For a viewer the picture repeats every loop (10 s at the defaults). Instead of
a clock the picture shows the position in the loop (bottom right), which
starts again at zero at every wrap.

With `SOURCE=live` every frame is encoded live, as before this change, with a
running clock in the picture. It needs far more CPU (see the table below).

## The 16-session recorder benchmark

Run the container with its defaults and point the recorder (or a stress
client) at the 16 channels `rtsp://<host>:8554/live/1/1` through
`rtsp://<host>:8554/live/1/16`. It gets 8 H.264 and 8 H.265 sessions at
1280x720, 25 fps and about 1 Mbit/s each. A client that builds its paths from
a channel number pattern should use `/live/1/<n>`; note that some clients
default to `/live/<n>/1`, which this server does not serve. If the benchmark
uses RTSP authentication, start the container with `AUTH=digest` and the same
user name and password as the client.

With the default `SOURCE=encoded` the streams cost almost no CPU. Measured on
December 6th, 2026 in Docker Desktop on an Apple Silicon Mac (arm64, 10 CPUs
for the VM) with 16 channels at 1280x720 and 25 fps and 16 clients pulling
all of them for 60 s:

| Mode    | `SOURCE=encoded`: start (encode) | `SOURCE=encoded`: CPU, real time | `SOURCE=live`: CPU, real time |
|---------|----------------------------------|----------------------------------|-------------------------------|
| `h264`  | 5 s                              | about 17%, 1.00                  | about 380%, 1.00              |
| `mixed` | 32 s                             | about 14%, 1.00                  | about 900% (saturated), 0.6   |
| `h265`  | 34 s                             | about 12%, 1.00                  | about 1000% (saturated), 0.3  |

CPU is in percent of one core; real time is seconds of media delivered per
second (every channel between 0.999 and 1.002 with replay). Memory was about
70 to 80 MiB with replay. The start time is the one-off encode of the 16 clips
before the server answers. In live mode x265 is the expensive part: on this
Mac even a single live H.265 channel at 1280x720 only reaches about 0.67 of
real time, so use live H.265 only at lower resolutions or frame rates and check
with `test/check-streams.sh` that it keeps up.

## Check the streams

`test/check-streams.sh` probes every channel with `ffprobe` and checks codec,
resolution, frame rate, keyframe interval and the audio track. Then it pulls
all channels at once for `REALTIME_SECONDS` (20 s; 0 skips it) and checks
that each gains as many seconds of media as of wall time, within 3%. It needs
`ffprobe`, `ffmpeg` and `perl` on the machine that runs it. Give it the same
settings as the server:

```
test/check-streams.sh 127.0.0.1:8554
STREAMS=4 AUTH=digest test/check-streams.sh 127.0.0.1:8554
```

To watch one channel:

```
ffplay -rtsp_transport tcp rtsp://127.0.0.1:8554/live/1/2
```

## Run without docker

On a machine with GStreamer, its RTSP server library and the x264 and x265
plugins (for example Homebrew's `gstreamer`):

```
cc -O2 -o rtsp-streams rtsp-streams.c \
    $(pkg-config --cflags --libs gstreamer-rtsp-server-1.0 gstreamer-1.0)
PATH=$PWD:$PATH ./run-stream.sh
```

## Stream from a webcam on Linux

```
docker run --rm -it -p 8554:8554 --device /dev/video0 rtsp-demo-server \
    rtsp-streams /webcam '( v4l2src device=/dev/video0 ! videoconvert ! queue ! x264enc tune=zerolatency bitrate=10000 ! rtph264pay name=pay0 pt=96 )'
```

The stream is then at `rtsp://<host>:8554/webcam`.
