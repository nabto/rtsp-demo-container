#!/bin/bash
# Serve STREAMS test streams over RTSP at rtsp://<host>:8554/live/1/<n>,
# n = 1..STREAMS. With CODECS=mixed, odd channels are H.264 and even channels
# are H.265, so 16 streams give 8 of each and the first k channels are always
# within one of an even split. Every stream has a test pattern with a clock and
# a "channel <n> <codec>" label, plus a silent PCMU audio track.
#
# All settings are environment variables with the defaults below, for example
#   docker run -e STREAMS=8 -e WIDTH=2880 -e HEIGHT=1620 -e BITRATE_KBPS=2000 ...
set -euo pipefail

# ---- Settings --------------------------------------------------------------
STREAMS=${STREAMS:-16}                     # number of channels
CODECS=${CODECS:-mixed}                    # mixed (odd H.264, even H.265), h264 or h265
WIDTH=${WIDTH:-1280}                       # pixels
HEIGHT=${HEIGHT:-720}                      # pixels
FRAMERATE=${FRAMERATE:-25}                 # frames per second
BITRATE_KBPS=${BITRATE_KBPS:-1000}         # target bitrate per stream
KEYFRAME_INTERVAL=${KEYFRAME_INTERVAL:-50} # frames between keyframes (50 = 2 s at 25 fps)
AUTH=${AUTH:-none}                         # none or digest
RTSP_USER=${RTSP_USER:-user}               # digest user name
RTSP_PASSWORD=${RTSP_PASSWORD:-password}   # digest password
PORT=${PORT:-8554}                         # RTSP port inside the container
# ----------------------------------------------------------------------------

die() { echo "run-stream.sh: $*" >&2; exit 2; }
is_count() { [[ $1 =~ ^[1-9][0-9]*$ ]]; }

for name in STREAMS WIDTH HEIGHT FRAMERATE BITRATE_KBPS KEYFRAME_INTERVAL PORT; do
    is_count "${!name}" || die "$name must be a positive integer, got '${!name}'"
done
case $CODECS in mixed | h264 | h265) ;; *) die "CODECS must be mixed, h264 or h265, got '$CODECS'" ;; esac
case $AUTH in none | digest) ;; *) die "AUTH must be none or digest, got '$AUTH'" ;; esac

codec_of() { # codec_of <channel>: h264 or h265
    if [ "$CODECS" = mixed ]; then
        if (($1 % 2 == 1)); then echo h264; else echo h265; fi
    else
        echo "$CODECS"
    fi
}

encoder_of() { # encoder_of <codec>: encoder, caps and RTP payloader
    case $1 in
    h264)
        # x264enc vbv-buf-capacity is in milliseconds
        echo "x264enc speed-preset=ultrafast tune=zerolatency bframes=0 ref=1" \
            "key-int-max=$KEYFRAME_INTERVAL bitrate=$BITRATE_KBPS pass=cbr vbv-buf-capacity=2000" \
            "! video/x-h264,profile=baseline" \
            "! rtph264pay name=pay0 pt=96 config-interval=-1"
        ;;
    h265)
        # x265 vbv-bufsize is in kbit: 2 s at the target rate, like the H.264 buffer
        echo "x265enc speed-preset=ultrafast tune=zerolatency" \
            "key-int-max=$KEYFRAME_INTERVAL bitrate=$BITRATE_KBPS" \
            "option-string=\"vbv-maxrate=$BITRATE_KBPS:vbv-bufsize=$((2 * BITRATE_KBPS))\"" \
            "! video/x-h265,profile=main" \
            "! rtph265pay name=pay0 pt=96 config-interval=-1"
        ;;
    esac
}

pipeline_of() { # pipeline_of <channel>: the GStreamer launch line for that channel
    local codec label
    codec=$(codec_of "$1")
    if [ "$codec" = h264 ]; then label="H.264"; else label="H.265"; fi
    echo "( videotestsrc is-live=true" \
        "! video/x-raw,width=$WIDTH,height=$HEIGHT,framerate=$FRAMERATE/1,format=I420" \
        "! textoverlay text=\"channel $1 $label\" valignment=top halignment=left font-desc=\"Sans, 36\"" \
        "! clockoverlay halignment=right valignment=bottom font-desc=\"Sans, 36\"" \
        "! $(encoder_of "$codec")" \
        "audiotestsrc is-live=true wave=silence" \
        "! audio/x-raw,rate=8000,channels=1,format=S16LE" \
        "! mulawenc ! rtppcmupay name=pay1 pt=0 )"
}

args=()
for ((n = 1; n <= STREAMS; n++)); do
    args+=("/live/1/$n" "$(pipeline_of "$n")")
    echo "channel $n: rtsp://<host>:$PORT/live/1/$n $(codec_of "$n")" \
        "${WIDTH}x${HEIGHT} ${FRAMERATE} fps ${BITRATE_KBPS} kbps keyframe every $KEYFRAME_INTERVAL frames"
done

auth_args=(--auth "$AUTH")
if [ "$AUTH" = digest ]; then
    auth_args+=(--user "$RTSP_USER" --password "$RTSP_PASSWORD")
fi

exec rtsp-streams --port "$PORT" "${auth_args[@]}" "${args[@]}"
