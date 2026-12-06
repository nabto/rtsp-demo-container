FROM debian:bookworm

# gstreamer1.0-plugins-ugly has x264enc, gstreamer1.0-plugins-bad has x265enc,
# gstreamer1.0-plugins-good has the RTP payloaders and mulawenc
RUN apt-get update && apt-get install -y build-essential pkg-config libgstrtspserver-1.0-dev \
        gstreamer1.0-plugins-ugly gstreamer1.0-plugins-bad gstreamer1.0-plugins-good \
    && rm -rf /var/lib/apt/lists/*

COPY rtsp-streams.c /tmp/
RUN gcc -O2 -Wall -o /usr/local/bin/rtsp-streams /tmp/rtsp-streams.c \
        $(pkg-config --cflags --libs gstreamer-rtsp-server-1.0 gstreamer-1.0) \
    && rm /tmp/rtsp-streams.c

COPY run-stream.sh /usr/local/bin/

# Default codec mode of the image: mixed, h264 or h265. Change it with
# docker build --build-arg CODECS=h265; docker run -e CODECS=... still overrides it.
ARG CODECS=mixed
ENV CODECS=${CODECS}

EXPOSE 8554
CMD [ "run-stream.sh" ]
