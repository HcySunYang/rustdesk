FROM rustdesk/rustdesk-server:1.1.16 AS upstream

FROM busybox:1.37-musl

LABEL org.opencontainers.image.title="vr/hbbr" \
      org.opencontainers.image.description="VibeRemote isolated RustDesk relay server (hbbr)"

COPY --from=upstream /usr/bin/hbbr /usr/bin/hbbr

WORKDIR /root

EXPOSE 21117/tcp 21119/tcp

CMD ["hbbr"]
