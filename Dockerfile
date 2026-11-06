FROM debian:bookworm

RUN apt update && apt install -y git gcc g++ build-essential autoconf libtool pkg-config cmake libgstrtspserver-1.0-dev libglib2.0-dev libgstreamer1.0-dev gstreamer1.0-plugins-ugly gstreamer1.0-plugins-good

# Clone edge-device-webrtc, pinned to a commit on the multiple-simulated-channels
# branch (multi-stream support in gst-rtsp-launch is not on main yet)
WORKDIR /tmp
RUN git clone -b multiple-simulated-channels --single-branch https://github.com/nabto/edge-device-webrtc \
    && cd edge-device-webrtc && git checkout dacb69413e78893efaeccce06efb4ca5d3357e58

WORKDIR /tmp/edge-device-webrtc/test-apps/rtsp-server/_build
RUN cmake ..
RUN make -j 8 install

EXPOSE 8554
COPY run-stream.sh /usr/bin/
RUN chmod +x /usr/bin/run-stream.sh

CMD [ "run-stream.sh" ]
