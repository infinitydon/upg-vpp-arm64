# Travelping UPF (UPG-VPP) for arm64

Builds [travelping/upg-vpp](https://github.com/travelping/upg-vpp) as a
`linux/arm64` container image, and tests it end to end against Open5GS and
free5GC with a simulated gNB and UE (UERANSIM). Upstream supports x86-64 only.

Developed and tested on Apple Silicon with OrbStack; UPG-VPP v2.0.0.

## Build

```bash
./build-upf-arm64.sh            # latest stable release tag
./build-upf-arm64.sh v2.0.0     # a specific tag, branch or commit
```

The script clones upstream into `./src`, applies pattern-based arm64 fix-ups
(Vectorscan instead of Hyperscan, `-march`, library paths, 64-byte cache
line), applies the source patches in [`patches/`](patches/README.md), and runs
the same four image builds as upstream's `make image`. Nothing is forked. If
a new release adds x86-only build settings, or a patch no longer applies, the
build stops and names the file. All options are documented at the top of the
script.

| Result | Tag |
|---|---|
| Default build, with the patches | `upg-vpp:<version>_release` |
| `UPF_PATCHES=none`, unmodified upstream sources | `upg-vpp:<version>_release-stock` |

Published images (arm64):
`ghcr.io/infinitydon/upg-vpp:v2.0.0_release-arm64` and
`ghcr.io/infinitydon/upg-vpp:v2.0.0_release-arm64-stock`.

## Patches

Three small PFCP fixes that UPG-VPP v2.0.0 needs to work with Open5GS 2.8.0
and free5GC v4.3.0. They are not ARM specific. See
[`patches/README.md`](patches/README.md).

## End-to-end tests

Each stack runs a 5G core without its own UPF, this UPF, a UERANSIM gNB and
UE, and a NAT container as the data network, on separate N2/N3/N4/N6 Docker
networks. The UPF uses the container interfaces through AF_PACKET (no DPDK,
no hugepages), so throughput figures from these tests are not benchmarks.

```bash
./5g-test-open5gs/run-test.sh     # Open5GS 2.8.0
./5g-test-free5gc/run-test.sh     # free5GC v4.3.0
./5g-test-open5gs/run-test.sh down   # stop (same for the other stack)
```

Each run checks the PFCP association, UE registration, PDU session, ping and
TCP (iperf3) through the UPF. The stacks share addresses, so starting one
stops the other. They pull the published arm64 image by default; to test a
local build, run `UPF_IMAGE=upg-vpp:v2.0.0_release ./run-test.sh`.

Control-plane settings the UPF depends on:

- Open5GS `smf.yaml`: `global.parameter.use_upg_vpp: true`
- free5GC `smfcfg.yaml`: `configuration.nwInstFqdnEncoding: true`

## Notes

- `5g-test-free5gc/free5gc/config` and `cert` come from
  [free5gc-compose](https://github.com/free5gc/free5gc-compose) v4.3.0. The
  certificates and keys are free5GC's public test material, and
  `webui-login.json` holds the web console's documented default account. None
  of it is for use outside a local test.
- Not tested: DPDK, IPv6 sessions, multiple UEs, handover, QoS enforcement,
  downlink buffering and paging, PacketRusher, and x86 builds of the patches.
