#!/bin/bash
# Hand the container's N3/N4/N6 interfaces to VPP (AF_PACKET) and start the UPF.
set -euo pipefail
N3_IP=10.100.3.2 N4_IP=10.100.4.2 N6_IP=10.100.6.2 DN_GW=10.100.6.100
mkdir -p /run/upf /run/vpp
: > /run/upf/init.conf

for name in N3 N4 N6; do
  ipv="${name}_IP"; ip4="${!ipv}"
  dev="$(ip -o -4 addr show | awk -v a="${ip4}" '{split($4,x,"/"); if (x[1]==a) print $2}')"
  [[ -n "${dev}" ]] || { echo "no interface with ${ip4}" >&2; exit 1; }
  mac="$(cat /sys/class/net/${dev}/address)"
  # The kernel must not answer for these addresses any more: VPP owns them.
  ip addr flush dev "${dev}"
  declare "${name}_IF=host-${dev}"
  cat >> /run/upf/init.conf <<CONF
create host-interface name ${dev} hw-addr ${mac}
set interface ip address host-${dev} ${ip4}/24
set interface state host-${dev} up
CONF
  echo "${name}: ${dev} (${mac}) ${ip4} -> VPP host-${dev}"
done

cat >> /run/upf/init.conf <<CONF
ip route add 0.0.0.0/0 via ${DN_GW} ${N6_IF}
upf pfcp endpoint ip ${N4_IP} vrf 0
upf node-id ip4 ${N4_IP}
upf nwi name internet vrf 0
upf specification release 16
upf gtpu endpoint ip ${N3_IP} nwi internet
CONF

exec /usr/bin/vpp -c /cfg/startup.conf
