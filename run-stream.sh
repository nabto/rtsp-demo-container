#!/bin/bash
# Serve STREAMS test streams over RTSP at rtsp://<host>:8554/live/1/<n>,
# n = 1..STREAMS. With CODECS=mixed, odd channels are H.264 and even channels
# are H.265, so 16 streams give 8 of each and the first k channels are always
# within one of an even split. Every stream has a test pattern with a
# "channel <n> <codec>" label, plus a silent PCMU audio track.
#
# SOURCE=encoded (the default) encodes a clip of about LOOP_SECONDS per channel
# once, when the container starts, and then replays it in an endless loop, which
# costs almost no CPU. The clip is a whole number of keyframe intervals long and
# rtsp-streams gives every frame a fresh time stamp, so a viewer sees one steady
# live stream; the picture repeats every loop and shows the position in the loop
# instead of a clock. SOURCE=live encodes every frame live, as before, with a
# running clock in the picture.
#
# All settings are environment variables with the defaults below, for example
#   docker run -e STREAMS=8 -e WIDTH=2880 -e HEIGHT=1620 -e BITRATE_KBPS=2000 ...
set -euo pipefail

# ---- Settings --------------------------------------------------------------
STREAMS=${STREAMS:-16}                     # number of channels
CODECS=${CODECS:-mixed}                    # mixed (odd H.264, even H.265), h264 or h265
SOURCE=${SOURCE:-encoded}                  # encoded (replay a clip) or live (encode live)
LOOP_SECONDS=${LOOP_SECONDS:-10}           # clip length for SOURCE=encoded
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

CLIP_DIR=${TMPDIR:-/tmp}/rtsp-demo-clips

die() { echo "run-stream.sh: $*" >&2; exit 2; }
is_count() { [[ $1 =~ ^[1-9][0-9]*$ ]]; }

for name in STREAMS LOOP_SECONDS WIDTH HEIGHT FRAMERATE BITRATE_KBPS KEYFRAME_INTERVAL PORT; do
    is_count "${!name}" || die "$name must be a positive integer, got '${!name}'"
done
case $CODECS in mixed | h264 | h265) ;; *) die "CODECS must be mixed, h264 or h265, got '$CODECS'" ;; esac
case $SOURCE in encoded | live) ;; *) die "SOURCE must be encoded or live, got '$SOURCE'" ;; esac
case $AUTH in none | digest) ;; *) die "AUTH must be none or digest, got '$AUTH'" ;; esac

# A whole number of keyframe intervals, at least LOOP_SECONDS long, so the loop
# point falls on a keyframe and the keyframe interval stays the same across it
LOOP_GOPS=$(((LOOP_SECONDS * FRAMERATE + KEYFRAME_INTERVAL - 1) / KEYFRAME_INTERVAL))
LOOP_FRAMES=$((LOOP_GOPS * KEYFRAME_INTERVAL))

codec_of() { # codec_of <channel>: h264 or h265
    if [ "$CODECS" = mixed ]; then
        if (($1 % 2 == 1)); then echo h264; else echo h265; fi
    else
        echo "$CODECS"
    fi
}

label_of() { # label_of <channel>: the text in the picture
    if [ "$(codec_of "$1")" = h264 ]; then echo "channel $1 H.264"; else echo "channel $1 H.265"; fi
}

encoder_of() { # encoder_of <codec> [extra x264 properties]: encoder and its caps
    case $1 in
    h264)
        # x264enc vbv-buf-capacity is in milliseconds
        echo "x264enc speed-preset=ultrafast tune=zerolatency bframes=0 ref=1" \
            "key-int-max=$KEYFRAME_INTERVAL bitrate=$BITRATE_KBPS pass=cbr vbv-buf-capacity=2000 ${2:-}" \
            "! video/x-h264,profile=baseline"
        ;;
    h265)
        # x265 vbv-bufsize is in kbit: 2 s at the target rate, like the H.264 buffer
        echo "x265enc speed-preset=ultrafast tune=zerolatency" \
            "key-int-max=$KEYFRAME_INTERVAL bitrate=$BITRATE_KBPS" \
            "option-string=\"vbv-maxrate=$BITRATE_KBPS:vbv-bufsize=$((2 * BITRATE_KBPS))\"" \
            "! video/x-h265,profile=main"
        ;;
    esac
}

payloader_of() { # payloader_of <codec>: RTP payloader, parameter sets with every keyframe
    echo "rtp${1}pay name=pay0 pt=96 config-interval=-1"
}

AUDIO="audiotestsrc is-live=true wave=silence ! audio/x-raw,rate=8000,channels=1,format=S16LE ! mulawenc ! rtppcmupay name=pay1 pt=0"

live_pipeline_of() { # live_pipeline_of <channel>: encode every frame live
    local codec
    codec=$(codec_of "$1")
    echo "( videotestsrc is-live=true" \
        "! video/x-raw,width=$WIDTH,height=$HEIGHT,framerate=$FRAMERATE/1,format=I420" \
        "! textoverlay text=\"$(label_of "$1")\" valignment=top halignment=left font-desc=\"Sans, 36\"" \
        "! clockoverlay halignment=right valignment=bottom font-desc=\"Sans, 36\"" \
        "! $(encoder_of "$codec") ! $(payloader_of "$codec") $AUDIO )"
}

clip_of() { echo "$CLIP_DIR/channel-$1.$(codec_of "$1")"; }

encode_clip() { # encode_clip <channel>: write the channel's clip, LOOP_FRAMES frames
    # One slice per frame, like a camera: zerolatency would cut every H.264
    # frame into one slice per thread, which some clients take for separate,
    # broken frames. Encoding speed does not matter here.
    local codec
    codec=$(codec_of "$1")
    # exec, so the background job's pid is the encoder itself and a signal
    # sent to it stops the encoder
    exec rtsp-streams --run "$(echo "videotestsrc num-buffers=$LOOP_FRAMES" \
        "! video/x-raw,width=$WIDTH,height=$HEIGHT,framerate=$FRAMERATE/1,format=I420" \
        "! textoverlay text=\"$(label_of "$1")\" valignment=top halignment=left font-desc=\"Sans, 36\"" \
        "! timeoverlay halignment=right valignment=bottom font-desc=\"Sans, 36\"" \
        "! $(encoder_of "$codec" "option-string=sliced-threads=0"),stream-format=byte-stream" \
        "! filesink location=$(clip_of "$1")")"
}

replay_pipeline_of() { # replay_pipeline_of <channel>: loop the clip, restamped by rtsp-streams
    local codec
    codec=$(codec_of "$1")
    echo "( multifilesrc location=$(clip_of "$1") loop=true" \
        "caps=\"video/x-$codec,stream-format=byte-stream,framerate=$FRAMERATE/1\"" \
        "! ${codec}parse ! video/x-$codec,alignment=au ! identity name=restamp" \
        "! $(payloader_of "$codec") $AUDIO )"
}

# Encoders running in the current batch: pids and their channels
encoder_pids=()
encoder_channels=()

stop_encoders() { # stop_encoders: end and reap the running encoders, drop all clips
    local pid
    for pid in "${encoder_pids[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done
    for pid in "${encoder_pids[@]}"; do wait "$pid" 2>/dev/null || true; done
    encoder_pids=()
    encoder_channels=()
    rm -rf "$CLIP_DIR"
}

on_signal() { # on_signal <name> <exit code>: stop while encoding, before serving
    trap '' TERM INT
    echo "run-stream.sh: $1 received while encoding the clips, stopping"
    stop_encoders
    exit "$2"
}

if [ "$SOURCE" = encoded ]; then
    # Encode the clips before serving anything, in batches of one per CPU. As
    # PID 1 in a container this script gets no default signal handling, so
    # docker stop (TERM) and Ctrl-C (INT) are trapped until the server starts.
    trap 'on_signal TERM 143' TERM
    trap 'on_signal INT 130' INT
    rm -rf "$CLIP_DIR"
    mkdir -p "$CLIP_DIR"
    batch=$(getconf _NPROCESSORS_ONLN)
    start=$(date +%s)
    for ((first = 1; first <= STREAMS; first += batch)); do
        for ((n = first; n < first + batch && n <= STREAMS; n++)); do
            encode_clip "$n" &
            encoder_pids+=($!)
            encoder_channels+=("$n")
        done
        for i in "${!encoder_pids[@]}"; do
            if ! wait "${encoder_pids[i]}"; then
                failed=${encoder_channels[i]}
                stop_encoders
                die "encoding the clip of channel $failed failed"
            fi
        done
        encoder_pids=()
        encoder_channels=()
    done
    for ((n = 1; n <= STREAMS; n++)); do
        [ -s "$(clip_of "$n")" ] || { stop_encoders; die "the clip of channel $n is empty"; }
    done
    echo "encoded $STREAMS clips of $LOOP_FRAMES frames in $(($(date +%s) - start)) s"
    # From here rtsp-streams handles TERM and INT itself
    trap - TERM INT
fi

args=()
for ((n = 1; n <= STREAMS; n++)); do
    if [ "$SOURCE" = encoded ]; then
        args+=("/live/1/$n" "$(replay_pipeline_of "$n")")
    else
        args+=("/live/1/$n" "$(live_pipeline_of "$n")")
    fi
    echo "channel $n: rtsp://<host>:$PORT/live/1/$n $(codec_of "$n") $SOURCE" \
        "${WIDTH}x${HEIGHT} ${FRAMERATE} fps ${BITRATE_KBPS} kbps keyframe every $KEYFRAME_INTERVAL frames"
done
if [ "$SOURCE" = encoded ]; then
    echo "each channel repeats every $LOOP_FRAMES frames ($((LOOP_FRAMES / FRAMERATE)) s)"
fi

auth_args=(--auth "$AUTH")
if [ "$AUTH" = digest ]; then
    auth_args+=(--user "$RTSP_USER" --password "$RTSP_PASSWORD")
fi

exec rtsp-streams --port "$PORT" "${auth_args[@]}" "${args[@]}"
