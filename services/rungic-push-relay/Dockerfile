# Follows Vapor's template Dockerfile: build with the static Swift stdlib, run on plain Ubuntu.
# No secrets in any layer: the TLS cert/key and the APNs .p8 are mounted at run time.

# ================================
# Build image
# ================================
FROM swift:6.2-noble AS build

WORKDIR /build

# Resolve dependencies first so this layer is cached while only sources change.
COPY ./Package.* ./
RUN swift package resolve \
        $([ -f ./Package.resolved ] && echo "--force-resolved-versions" || true)

COPY . .

RUN swift build -c release \
        --product rungic-push-relay \
        --static-swift-stdlib

WORKDIR /staging
RUN cp "$(swift build --package-path /build -c release --show-bin-path)/rungic-push-relay" ./ \
    && cp "/usr/libexec/swift/linux/swift-backtrace-static" ./

# ================================
# Run image
# ================================
FROM ubuntu:noble

RUN export DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true \
    && apt-get -q update \
    && apt-get -q dist-upgrade -y \
    && apt-get -q install -y --no-install-recommends ca-certificates \
    && rm -r /var/lib/apt/lists/*

RUN useradd --user-group --create-home --system --skel /dev/null --home-dir /app relay \
    && mkdir -m 0700 /data \
    && chown relay:relay /data

WORKDIR /app
COPY --from=build --chown=relay:relay /staging /app

# Readable backtraces on crash, using the static backtracer shipped next to the binary.
ENV SWIFT_BACKTRACE=enable=yes,sanitize=yes,threads=all,images=all,interactive=no,swift-backtrace=./swift-backtrace-static
ENV RELAY_PORT=47400 RELAY_DATA=/data

USER relay:relay
VOLUME /data
EXPOSE 47400

ENTRYPOINT ["./rungic-push-relay"]
CMD ["serve", "--env", "production"]
