# Source patches applied by build-upf-arm64.sh

These are applied to the upg-vpp checkout by default. They are not ARM
specific. 0001-0003 fix PFCP behaviour in UPG-VPP v2.0.0 that stops it working
with Open5GS 2.8.0 (0001, 0002; test in `5g-test-open5gs/`) or free5GC v4.3.0
(0003; test in `5g-test-free5gc/`) as the control plane. 0004 and 0005 fix the
per-session rate limiter (QER MBR), which otherwise throttles a session far
below its configured rate (test in `5g-test-dpdk/`).

| Patch | Problem in v2.0.0 | Change |
|---|---|---|
| 0001-accept-buff-apply-action-as-drop | A FAR with Apply Action BUFF (Open5GS sends BUFF+NOCP for the downlink FAR at session setup) is rejected with "unsupported apply action", so no PDU session can be established. | BUFF without FORW is accepted and treated as DROP. Packets are dropped, not buffered, until the SMF switches the FAR to FORW. |
| 0002-sdf-filter-address-family | A PDR whose SDF filters cover only one address family (Open5GS installs an IPv6-only one for router solicitations) matches every packet of the other family, so all uplink IPv4 is sent to the SMF. | A PDR only receives an address family its filters cover. |
| 0003-rule-without-network-instance | A PDR or FAR without a Network Instance (free5GC's downlink FAR has none at session setup) needs a default NWI, which cannot be configured. The failed lookup is not checked, so the rule gets an out-of-range NWI index; this was seen to crash VPP with a segfault. | With exactly one NWI configured, that NWI is used. Otherwise the rule is rejected with "no default NWI is configured". |
| 0004-qer-burst-scales-with-rate | The MBR policer's bucket is a fixed 10 kB (about seven full-size packets) and is refilled once per batch of packets, so most of each batch is dropped whatever the MBR is. With a 10 Gbit/s MBR, iperf3 lost thousands of packets per run to "dropped because of QER MBR". | The bucket holds 100 ms of traffic at the MBR, and at least 10 kB. Short-term rate can exceed the MBR by that burst. |
| 0005-tokenbucket-time-precision | The policer keeps time in a 32-bit float. Its step grows with VPP's uptime (1 ms after about 2.3 hours, 8 ms after about 18 hours), and tokens are only added on a step. Derived from the code, not observed: with the 10 kB bucket a session would be capped near 80 Mbit/s after 2.3 hours and 10 Mbit/s after 18 hours. | Time is kept as a 64-bit float. |

The build skips a patch that the checked-out release already contains and
stops if one no longer applies. `UPF_PATCHES=none` builds unmodified upstream
sources and tags the image `..._release-stock`. The names of the patches that
went into an image are in its `arm64-build.source-patches` label.

free5GC also needs `nwInstFqdnEncoding: true` in the SMF configuration: by
default it sends the Network Instance as a plain string, and UPG-VPP only
matches the DNS label encoding ("no such NWI is configured"). That is a
configuration matter, so there is no patch for it.
