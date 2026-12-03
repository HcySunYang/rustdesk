FROM rustdesk/rustdesk-server:1.1.16 AS upstream

FROM busybox:1.37-musl

LABEL org.opencontainers.image.title="vr/hbbs" \
      org.opencontainers.image.description="VibeRemote isolated RustDesk rendezvous/ID server (hbbs)"

COPY --from=upstream /usr/bin/hbbs /usr/bin/hbbs

WORKDIR /root

EXPOSE 21115/tcp 21116/tcp 21116/udp 21118/tcp

CMD ["hbbs"]
