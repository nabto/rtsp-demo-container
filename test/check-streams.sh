#!/bin/bash
# Probe every channel of a running rtsp-demo-server with ffprobe and check its
# codec, resolution, frame rate and keyframe interval against the settings and
# that it has the PCMU audio track.
# Needs ffprobe on the machine that runs it. Probes one channel at a time.
#
# usage: test/check-streams.sh [HOST:PORT]     (default 127.0.0.1:8554)
#
# Pass the same settings the server was started with, for example
#   STREAMS=4 CODECS=mixed test/check-streams.sh 127.0.0.1:8554
# With AUTH=digest it also checks that a request without credentials is refused.
set -euo pipefail

ADDR=${1:-127.0.0.1:8554}
STREAMS=${STREAMS:-16}
CODECS=${CODECS:-mixed}
WIDTH=${WIDTH:-1280}
HEIGHT=${HEIGHT:-720}
FRAMERATE=${FRAMERATE:-25}
KEYFRAME_INTERVAL=${KEYFRAME_INTERVAL:-50}
AUTH=${AUTH:-none}
RTSP_USER=${RTSP_USER:-user}
RTSP_PASSWORD=${RTSP_PASSWORD:-password}
# Long enough to see two keyframes when the probe joins right after one: two
# keyframe intervals and two seconds more (6 s at the defaults). Set
# SECONDS_PER_PROBE to override.
SECONDS_PER_PROBE=${SECONDS_PER_PROBE:-$(((2 * KEYFRAME_INTERVAL + FRAMERATE - 1) / FRAMERATE + 2))}

credentials=""
if [ "$AUTH" = digest ]; then
    credentials="$RTSP_USER:$RTSP_PASSWORD@"
fi

failed=0
h264=0
h265=0
for ((n = 1; n <= STREAMS; n++)); do
    url="rtsp://$credentials$ADDR/live/1/$n"
    if [ "$CODECS" = mixed ]; then
        if ((n % 2 == 1)); then want=h264; else want=hevc; fi
    elif [ "$CODECS" = h265 ]; then
        want=hevc
    else
        want=h264
    fi
    info=$(ffprobe -v error -rtsp_transport tcp -timeout 10000000 -select_streams v:0 \
        -show_entries stream=codec_name,width,height,r_frame_rate -of csv=p=0 "$url" || true)
    audio=$(ffprobe -v error -rtsp_transport tcp -timeout 10000000 -select_streams a:0 \
        -show_entries stream=codec_name,sample_rate -of csv=p=0 "$url" || true)
    # Frames between consecutive keyframes over a few seconds of packets. A
    # frame sent as several slices arrives as several packets with the same
    # pts, so a frame starts where the pts changes. The very first packet may
    # have no pts; a keyframe packet right after it belongs to the same frame.
    gaps=$(ffprobe -v error -rtsp_transport tcp -timeout 10000000 -select_streams v:0 \
        -read_intervals "%+$SECONDS_PER_PROBE" -show_entries packet=pts,flags -of csv=p=0 "$url" |
        awk -F, 'NR > 1 && ($1 == last || (last == "N/A" && lastkey && $2 ~ /K/)) { last = $1; next }
            { last = $1; lastkey = ($2 ~ /K/) }
            $2 ~ /K/ { if (seen) { printf "%s%d", sep, count; sep = " " } seen = 1; count = 0 }
            { count++ }' || true)
    expected="$want,$WIDTH,$HEIGHT,$FRAMERATE/1"
    gop_ok=1
    [ -n "$gaps" ] || gop_ok=0
    for g in $gaps; do [ "$g" = "$KEYFRAME_INTERVAL" ] || gop_ok=0; done
    if [ "$info" = "$expected" ] && [ $gop_ok = 1 ] && [ "$audio" = "pcm_mulaw,8000" ]; then
        echo "PASS  /live/1/$n $info audio $audio keyframe gaps: $gaps"
        if [ "$want" = h264 ]; then h264=$((h264 + 1)); else h265=$((h265 + 1)); fi
    else
        echo "FAIL  /live/1/$n got '$info' audio '$audio' keyframe gaps '$gaps', want '$expected' audio 'pcm_mulaw,8000' every $KEYFRAME_INTERVAL frames"
        failed=1
    fi
done

if [ "$AUTH" = digest ]; then
    if ffprobe -v error -rtsp_transport tcp -timeout 5000000 "rtsp://$ADDR/live/1/1" >/dev/null 2>&1; then
        echo "FAIL  /live/1/1 answered without credentials"
        failed=1
    else
        echo "PASS  /live/1/1 refused without credentials"
    fi
fi

echo "$h264 H.264 and $h265 H.265 channels passed of $STREAMS"
exit $failed
