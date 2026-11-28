#!/usr/bin/env bash
# Bring up Open5GS (no UPF) + Travelping UPF + UERANSIM and check the data path.
#   ./run-test.sh          run the test and leave the stack up
#   ./run-test.sh down     stop and remove everything
#   UPF_IMAGE=<image> ./run-test.sh    test a different UPF image
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
if [[ "${1:-}" == "down" ]]; then docker compose down; exit 0; fi

step() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
# vppctl exits non-zero when its stdin closes early, so its status is not used.
vpp() { docker compose exec -T upf vppctl "$@" </dev/null || true; }
# The UE: UERANSIM's "ue" service by default. ../5g-test-dpdk/run-test.sh can swap
# in PacketRusher, which runs gNB and UE in one service and the UE in a VRF.
UE_SVC="${UE_SVC:-ue}" UE_READY="${UE_READY:-TUN interface}" UE_DEV="${UE_DEV:-uesimtun}" UE_RUN="${UE_RUN:-}"
ue() { docker compose exec -T "${UE_SVC}" "$@" </dev/null; }
fail() { printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2; exit 1; }

# The free5GC stack uses the same addresses; only one can be up.
(cd ../5g-test-free5gc && docker compose down -v) >/dev/null 2>&1 || true
docker compose down >/dev/null 2>&1 || true

step "Starting database, UPF and data network"
docker compose up -d --build mongo upf dn >/dev/null 2>&1
for _ in $(seq 1 30); do
  docker compose exec -T mongo mongosh --quiet --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1 && break; sleep 1
done
docker compose exec -T mongo mongosh --quiet open5gs --file /dev/stdin < open5gs/add-subscriber.js | tail -1
for _ in $(seq 1 30); do vpp show upf gtpu endpoint 2>/dev/null | grep -q 10.100.3.2 && break; sleep 1; done
vpp show version

step "Starting Open5GS control plane, gNB and UE"
docker compose up -d >/dev/null 2>&1

step "PFCP association (SMF <-> UPF)"
for _ in $(seq 1 30); do vpp show upf association | grep -q 10.100.4.10 && break; sleep 1; done
vpp show upf association | grep -q 10.100.4.10 || fail "no PFCP association"
vpp show upf association

step "UE registration and PDU session"
for _ in $(seq 1 40); do docker compose logs "${UE_SVC}" 2>&1 | grep -q "${UE_READY}" && break; sleep 1; done
docker compose logs "${UE_SVC}" 2>&1 | grep -E "Registration is successful|PDU Session establishment is successful|Receive RegAccept|${UE_READY}" || true
docker compose logs "${UE_SVC}" 2>&1 | grep -q "${UE_READY}" \
  || { docker compose logs "${UE_SVC}" 2>&1 | grep -v debug | tail -5; fail "PDU session was not established"; }
ue_ip="$(ue ip -4 -o addr show | awk -v d="^${UE_DEV}" '$2 ~ d {print $4}' | cut -d/ -f1 | head -1)"
[[ -n "${ue_ip}" ]] || fail "the UE has no address"

step "UE -> data network through the UPF (ICMP)"
ue ${UE_RUN} ping -I "${ue_ip}" -c 5 -W 2 10.100.6.100 | tail -3 || fail "no user-plane connectivity"

step "UE -> data network through the UPF (TCP, iperf3, 5 s)"
docker compose exec -d dn iperf3 -s -1
sleep 1
ue ${UE_RUN} iperf3 -c 10.100.6.100 -B "${ue_ip}" -t 5 | tail -4 | head -2

step "UPF session"
vpp show upf session | grep -E 'Session id|User ID|Last packets|FAR#|addr4=' | cut -c1-120
printf '\n\033[1;32mPASS\033[0m  (stack left running; ./run-test.sh down to stop)\n'
