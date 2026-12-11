ARG ALPINE_VERSION=3.25
ARG DOCKER_SCOUT_VERSION=1.30.0

# ---------------------------------------------------------------------------
# Docker Scout: pinned release, verified against the release checksums file
FROM alpine:${ALPINE_VERSION} AS scout
ARG DOCKER_SCOUT_VERSION
ARG TARGETARCH
RUN apk add --no-cache curl
WORKDIR /tmp/scout
RUN set -eu; \
    base="https://github.com/docker/scout-cli/releases/download/v${DOCKER_SCOUT_VERSION}"; \
    asset="docker-scout_${DOCKER_SCOUT_VERSION}_linux_${TARGETARCH:-amd64}.tar.gz"; \
    sums="docker-scout_${DOCKER_SCOUT_VERSION}_checksums.txt"; \
    curl -fsSLO "${base}/${asset}"; \
    curl -fsSLO "${base}/${sums}"; \
    grep " ${asset}\$" "${sums}" | sha256sum -c -; \
    tar -xzf "${asset}" docker-scout; \
    install -D -m 0755 docker-scout /out/docker-scout

# ---------------------------------------------------------------------------
FROM alpine:${ALPINE_VERSION}

RUN apk add --no-cache \
        bash \
        gawk \
    && apk upgrade --no-cache

RUN addgroup -g 65522 buildpiper && \
    adduser -D -u 65522 -G buildpiper -h /home/buildpiper buildpiper

RUN mkdir -p \
        /bp/data \
        /bp/execution_dir \
        /bp/workspace \
        /opt/buildpiper/shell-functions \
        /opt/buildpiper/data \
        /opt/docker-scout \
        /home/buildpiper/.docker/scout && \
    chown -R buildpiper:buildpiper \
        /bp \
        /opt/buildpiper \
        /home/buildpiper

COPY --from=scout /out/docker-scout /opt/docker-scout/docker-scout

USER buildpiper

ENV HOME=/home/buildpiper
ENV DOCKER_SCOUT_INSTALL_DIR=/opt/docker-scout
ENV PATH="${DOCKER_SCOUT_INSTALL_DIR}:${PATH}"

RUN docker-scout version

COPY --chown=buildpiper:buildpiper build.sh /home/buildpiper/build.sh
COPY --chown=buildpiper:buildpiper BP-BASE-SHELL-STEPS/ /opt/buildpiper/shell-functions/

RUN chmod +x /home/buildpiper/build.sh

ENV ACTIVITY_SUB_TASK_CODE=BP-BASE-IMAGE-VALIDATOR
ENV SLEEP_DURATION=0s

WORKDIR /home/buildpiper

ENTRYPOINT ["./build.sh"]