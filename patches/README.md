# Source patches applied by build-upf-arm64.sh

These are applied to the upg-vpp checkout by default. They are not ARM
specific: they fix PFCP behaviour in UPG-VPP v2.0.0 that stops it working
with Open5GS 2.8.0 (0001, 0002; test in `5g-test-open5gs/`) or free5GC v4.3.0 (0003;
test in `5g-test-free5gc/`) as the control plane.

| Patch | Problem in v2.0.0 | Change |
|---|---|---|
| 0001-accept-buff-apply-action-as-drop | A FAR with Apply Action BUFF (Open5GS sends BUFF+NOCP for the downlink FAR at session setup) is rejected with "unsupported apply action", so no PDU session can be established. | BUFF without FORW is accepted and treated as DROP. Packets are dropped, not buffered, until the SMF switches the FAR to FORW. |
| 0002-sdf-filter-address-family | A PDR whose SDF filters cover only one address family (Open5GS installs an IPv6-only one for router solicitations) matches every packet of the other family, so all uplink IPv4 is sent to the SMF. | A PDR only receives an address family its filters cover. |
| 0003-rule-without-network-instance | A PDR or FAR without a Network Instance (free5GC's downlink FAR has none at session setup) needs a default NWI, which cannot be configured. The failed lookup is not checked, so the rule gets an out-of-range NWI index; this was seen to crash VPP with a segfault. | With exactly one NWI configured, that NWI is used. Otherwise the rule is rejected with "no default NWI is configured". |

The build skips a patch that the checked-out release already contains and
stops if one no longer applies. `UPF_PATCHES=none` builds unmodified upstream
sources and tags the image `..._release-stock`. The names of the patches that
went into an image are in its `arm64-build.source-patches` label.

free5GC also needs `nwInstFqdnEncoding: true` in the SMF configuration: by
default it sends the Network Instance as a plain string, and UPG-VPP only
matches the DNS label encoding ("no such NWI is configured"). That is a
configuration matter, so there is no patch for it.
