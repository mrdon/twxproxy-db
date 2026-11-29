# twx-port: runtime image for the port's headless proxy (twxpd).
# twxpd is a static linux-x86_64 binary built by `make build` into out/bin/linux-x86_64/, which compose
# bind-mounts read-only, so rebuilding the port never needs an image rebuild.
FROM debian:bookworm-slim
COPY twx-port-entrypoint twx-port-healthcheck /usr/local/bin/
RUN chmod +x /usr/local/bin/twx-port-* && mkdir -p /port/out /port/prog
ENV TWX_DB=test TWX_SERVER_HOST=twgs TWX_SERVER_PORT=23 TWX_LISTEN_PORT=2300 TWX_SECTORS=1000 \
    TWX_ACCEPT_EXTERNAL=1 TWX_EXTERNAL_ADDRESS="172.* 10.* 192.168.*"
EXPOSE 2300
HEALTHCHECK --interval=5s --timeout=3s --start-period=20s --retries=6 CMD ["/usr/local/bin/twx-port-healthcheck"]
ENTRYPOINT ["/usr/local/bin/twx-port-entrypoint"]
