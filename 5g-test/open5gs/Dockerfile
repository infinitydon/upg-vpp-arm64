# Open5GS 5G core control plane (no UPF) from the upstream PPA, arm64-capable.
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && \
    apt-get install -y --no-install-recommends software-properties-common gnupg ca-certificates && \
    add-apt-repository -y ppa:open5gs/latest && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      open5gs-nrf open5gs-scp open5gs-amf open5gs-smf open5gs-ausf \
      open5gs-udm open5gs-udr open5gs-pcf open5gs-nssf open5gs-bsf \
      iproute2 iputils-ping tcpdump && \
    rm -rf /var/lib/apt/lists/*
