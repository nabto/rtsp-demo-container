#!/bin/bash
# Probe every channel of a running rtsp-demo-server with ffprobe and check its
# codec, resolution, frame rate and keyframe interval against the settings and
# that it has the PCMU audio track.
# Needs ffprobe, ffmpeg and perl on the machine that runs it. The format checks
# probe one channel at a time.
#
# usage: test/check-streams.sh [HOST:PORT]     (default 127.0.0.1:8554)
#
# Pass the same settings the server was started with, for example
#   STREAMS=4 CODECS=mixed test/check-streams.sh 127.0.0.1:8554
# With AUTH=digest it also checks that a request without credentials is refused.
# Last, it pulls all channels at once and checks that each keeps real time.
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
# Wall time of the real-time check with all channels pulled at once; 0 skips it
REALTIME_SECONDS=${REALTIME_SECONDS:-20}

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

# Real time: pull every channel at once with one ffmpeg and check that each
# gains REALTIME_SECONDS of media (within 3%) in REALTIME_SECONDS of wall time
if [ "$REALTIME_SECONDS" -gt 0 ]; then
    tmp=$(mktemp -d)
    inputs=()
    outputs=()
    for ((n = 1; n <= STREAMS; n++)); do
        inputs+=(-analyzeduration 500000 -rtsp_transport tcp -i "rtsp://$credentials$ADDR/live/1/$n")
        outputs+=(-map "$((n - 1)):v" -c copy -flush_packets 1 -f mpegts "$tmp/$n.ts")
    done
    ffmpeg -nostdin -v error "${inputs[@]}" "${outputs[@]}" &
    pull=$!
    # media <n>: time stamp of the last video packet received so far
    media() { ffprobe -v error -select_streams v:0 -show_entries packet=pts_time -of csv=p=0 "$tmp/$1.ts" 2>/dev/null |
        awk -F, '$1 != "N/A" { t = $1 } END { print t + 0 }'; }
    waited=0
    until [ -s "$tmp/$STREAMS.ts" ] || [ $waited -ge 120 ]; do sleep 1; waited=$((waited + 1)); done
    sleep 2
    now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
    before=()
    t_before=()
    for ((n = 1; n <= STREAMS; n++)); do t_before[n]=$(now); before[n]=$(media "$n"); done
    sleep "$REALTIME_SECONDS"
    for ((n = 1; n <= STREAMS; n++)); do
        t_after=$(now)
        after=$(media "$n")
        read -r wall factor < <(awk -v a="${before[n]}" -v b="$after" -v t0="${t_before[n]}" -v t1="$t_after" \
            'BEGIN { printf "%.1f %.3f\n", t1 - t0, (b - a) / (t1 - t0) }')
        if awk -v f="$factor" 'BEGIN { exit !(f >= 0.97 && f <= 1.03) }'; then
            echo "PASS  /live/1/$n real time: $factor media seconds per second over $wall s"
        else
            echo "FAIL  /live/1/$n real time: $factor media seconds per second over $wall s, want 0.97 to 1.03"
            failed=1
        fi
    done
    kill "$pull" 2>/dev/null || true
    wait "$pull" 2>/dev/null || true
    rm -rf "$tmp"
fi
exit $failed
