# The arm64 Travelping UPF image plus the tools the test entrypoint needs.
ARG UPF_IMAGE=ghcr.io/infinitydon/upg-vpp:v2.0.0_release-arm64
FROM ${UPF_IMAGE}
RUN apt-get update && apt-get install -y --no-install-recommends iproute2 tcpdump && rm -rf /var/lib/apt/lists/*
