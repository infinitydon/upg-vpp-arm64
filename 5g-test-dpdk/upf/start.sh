#!/bin/bash
# Start the UPF on the three NICs the VM handed to DPDK (see ../lima-upf-dpdk.yaml).
set -euo pipefail
N3_IP=10.100.3.2 N4_IP=10.100.4.2 N6_IP=10.100.6.2 DN_GW=10.100.6.100
DEVICES=/run/upf-dpdk/devices
[[ "$(wc -l < "${DEVICES}" 2>/dev/null || echo 0)" -eq 3 ]] \
  || { echo "expected three DPDK NICs in ${DEVICES}; is this the upf-dpdk Lima VM?" >&2; exit 1; }
mkdir -p /run/upf /run/vpp

{
  cat /dpdk/startup.conf
  echo "dpdk {"
  echo "  uio-driver vfio-pci"
  while read -r name pci; do
    echo "  dev ${pci} { name ${name} }"
    echo "${name}: PCI ${pci} -> VPP ${name} (DPDK)" >&2
  done < "${DEVICES}"
  echo "}"
} > /run/upf/startup.conf

cat > /run/upf/init.conf <<CONF
set interface ip address n3 ${N3_IP}/24
set interface ip address n4 ${N4_IP}/24
set interface ip address n6 ${N6_IP}/24
set interface state n3 up
set interface state n4 up
set interface state n6 up
ip route add 0.0.0.0/0 via ${DN_GW} n6
upf pfcp endpoint ip ${N4_IP} vrf 0
upf node-id ip4 ${N4_IP}
upf nwi name internet vrf 0
upf specification release 16
upf gtpu endpoint ip ${N3_IP} nwi internet
CONF

exec /usr/bin/vpp -c /run/upf/startup.conf
