FROM nginx:1.27-alpine

LABEL org.opencontainers.image.title="vr/nginx" \
      org.opencontainers.image.description="VibeRemote isolated TLS 9443 WSS & API gateway"

COPY nginx.conf /etc/nginx/nginx.conf

EXPOSE 9443/tcp
