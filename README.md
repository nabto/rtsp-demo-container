# RTSP test service

A container for hosting RTSP test streams: 16 channels at
`rtsp://<host>:8554/live/1/1` through `rtsp://<host>:8554/live/1/16`, each with
an H.264 (or H.265) test pattern and a silent PCMU audio track. Resolution,
bitrate, codec and digest auth are set at the top of `run-stream.sh`.

## Build container

```
docker build -t rtsp-demo-server .
```

## Run

```
docker run --rm -it -p 8554:8554 rtsp-demo-server
```

## Debug

First start interactive session:

```
docker run --rm -p8554:8554 -it rtsp-demo-server bash
```

Then manually run the service:

```
$ gst-rtsp-launch --gst-debug-level=3 "( videotestsrc is-live=1 ! clockoverlay halignment=right valignment=bottom font-desc=\"Sans, 36\" ! x264enc speed-preset=ultrafast tune=zerolatency ! rtph264pay name=pay0 pt=96 )"
```

## Test

```
ffplay  -probesize 32 -sync ext -rtsp_flags prefer_tcp rtsp://127.0.0.1:8554/live/1/1
```


## Stream from a webcam on linux

```
docker run --rm -p8554:8554 -it --device /dev/video0 rtsp-demo-server bash
```

and then run

```
gst-rtsp-launch '( v4l2src device=/dev/video0 ! videoconvert ! queue ! x264enc tune="zerolatency" byte-stream=true bitrate=10000 ! rtph264pay name=pay0 pt=96 )'
```
