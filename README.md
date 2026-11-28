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
and free5GC v4.3.0, and two fixes to its per-session rate limiter, which
otherwise throttles a session far below its configured rate. They are not ARM
specific. See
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

### With DPDK

`5g-test-dpdk` runs the same two tests with the UPF on DPDK. OrbStack and
Docker Desktop cannot do this (shared kernel, no hugepages, no PCI NICs), so
the test uses a [Lima](https://lima-vm.io) VM with its own kernel, 2 MB
hugepages and virtio-net NICs. Three of the NICs are bound to `vfio-pci`
(no-IOMMU mode) and driven by VPP's DPDK plugin as N3, N4 and N6; the gNB, SMF
and data network reach them through the VM's remaining NIC.

```bash
brew install lima
./5g-test-dpdk/run-test.sh open5gs    # or: free5gc
RAN=ueransim ./5g-test-dpdk/run-test.sh open5gs
./5g-test-dpdk/run-test.sh down       # stop the containers
./5g-test-dpdk/run-test.sh vm-stop    # stop the VM (vm-delete removes it)
```

The first run creates the VM (4 vCPUs, 6 GB RAM), which takes a few minutes.
Behind a TLS-inspecting proxy the script copies the CA certificates an admin
installed on the Mac into the VM, as the build script does
(`EXTRA_CA_CERTS=none` to skip).

The gNB and UE are [PacketRusher](https://github.com/HewlettPackard/PacketRusher)
by default, built from a pinned commit and run with its eBPF user plane.
UERANSIM moves every packet through user space and is the bottleneck well
before the UPF. After the functional checks the script prints iperf3 TCP
throughput and the UPF's rate-limiter drops. Seen on an Apple Silicon laptop,
10 s runs, one UE:

| gNB/UE | Core | UPF image | Uplink 1 / 4 streams | Downlink 1 / 4 streams |
|---|---|---|---|---|
| PacketRusher | Open5GS | patches 0001-0005 | 1.39 / 1.37 Gbit/s | 1.46 / 1.36 Gbit/s |
| PacketRusher | free5GC | patches 0001-0005 | 1.39 / 1.40 Gbit/s | 1.47 / 1.40 Gbit/s |
| PacketRusher | Open5GS | patches 0001-0003 | 499 / 625 Mbit/s | 541 / 577 Mbit/s |
| PacketRusher | free5GC | patches 0001-0003 | 568 / 509 Mbit/s | 444 / 540 Mbit/s |
| UERANSIM | Open5GS | patches 0001-0003 | 109 / 225 Mbit/s | 132 / 269 Mbit/s |

These are not UPF benchmarks: the top rows are at the limit of the test bed,
not of the UPF. Lima's virtual switch carries about 3 Gbit/s of 1400-byte
packets between two kernel NICs, and a packet through the UPF crosses it
twice.

Without patches 0004 and 0005 the UPF dropped thousands of packets per run in
its session rate limiter although the limit was 10 Gbit/s, and TCP backed
off; with them it dropped none. With the subscriber limited to 100 Mbit/s the
patched UPF let 92 Mbit/s of TCP through in both directions, so the limit is
still enforced. See [`patches/README.md`](patches/README.md).

What this covers: the DPDK plugin of the arm64 build, hugepage memory, PCI
binding and DPDK's virtio driver, with both cores. What it does not: other NIC
drivers (Intel, Mellanox, ENA, vmxnet3), multiple queues or worker threads,
several UEs, and performance on real hardware.

Control-plane settings the UPF depends on:

- Open5GS `smf.yaml`: `global.parameter.use_upg_vpp: true`
- free5GC `smfcfg.yaml`: `configuration.nwInstFqdnEncoding: true`, and a
  `urrThreshold` well above the shipped 1000 bytes (see Notes)

## Notes

- `5g-test-free5gc/free5gc/config` and `cert` come from
  [free5gc-compose](https://github.com/free5gc/free5gc-compose) v4.3.0. The
  certificates and keys are free5GC's public test material, and
  `webui-login.json` holds the web console's documented default account. None
  of it is for use outside a local test.
- The Lima VM's virtio NICs advertise a 9000-byte MTU without multi-buffer
  receive, so the DPDK test gives VPP 9216-byte buffers
  (`5g-test-dpdk/upf/startup.conf`). NICs that support receive scatter do not
  need this.
- free5GC ships `urrThreshold: 1000` (bytes) in `smfcfg.yaml`. The UPF then
  sends a usage report for almost every packet; at a few hundred Mbit/s the
  SMF's PFCP queue overflowed and the session was lost. The test config uses
  100 MB.
- Subscribers are provisioned with 10 Gbit/s rate limits so the limit is not
  what the tests measure.
- Not tested: IPv6 sessions, multiple UEs, handover, QoS enforcement,
  downlink buffering and paging, and x86 builds of the patches.
