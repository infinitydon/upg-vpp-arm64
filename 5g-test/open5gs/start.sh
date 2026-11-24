#!/bin/bash
# Start the Open5GS 5G control plane (no UPF) in one container.
set -e
C=/etc/open5gs
# N2: AMF listens for the gNB on the core network.
sed -i '/^  ngap:/,/^  metrics:/ s/127\.0\.0\.5/10.100.0.10/' $C/amf.yaml
# Subscriber database.
sed -i 's#mongodb://localhost/open5gs#mongodb://10.100.0.2/open5gs#' $C/udr.yaml $C/pcf.yaml
cp /cfg/smf.yaml $C/smf.yaml
mkdir -p /var/log/open5gs

open5gs-nrfd & sleep 2
open5gs-scpd & sleep 2
for nf in amf smf ausf udm udr pcf nssf bsf; do open5gs-${nf}d & done
wait -n
echo "an Open5GS function exited" >&2
exit 1
