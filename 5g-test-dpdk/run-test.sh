#!/usr/bin/env bash
# Run one of the 5G end-to-end tests with the UPF on DPDK, inside a Lima VM.
#   ./run-test.sh [open5gs|free5gc]   run the test (default: open5gs), leave it up
#   ./run-test.sh down                stop the test containers
#   ./run-test.sh vm-stop             stop the VM
#   ./run-test.sh vm-delete           delete the VM
#   RAN=ueransim ./run-test.sh ...    use UERANSIM instead of PacketRusher as gNB/UE
# Needs Lima on macOS (brew install lima) and the docker CLI.
# EXTRA_CA_CERTS=auto|none|PATH  as in ../build-upf-arm64.sh, for the VM.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
HERE="$(pwd)"
VM="${VM:-upf-dpdk}"
EXTRA_CA_CERTS="${EXTRA_CA_CERTS:-auto}"
RAN="${RAN:-packetrusher}"

step() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2; exit 1; }
vm() { limactl shell "${VM}" sudo "$@" 2>/dev/null; }
command -v limactl >/dev/null || fail "limactl not found (brew install lima)"
status="$(limactl list --format '{{.Status}}' "${VM}" 2>/dev/null || true)"

case "${1:-open5gs}" in
  vm-stop)   limactl stop "${VM}"; exit 0 ;;
  vm-delete) limactl delete -f "${VM}"; exit 0 ;;
  down|open5gs|free5gc) target="${1:-open5gs}" ;;
  *) fail "usage: $0 [open5gs|free5gc|down|vm-stop|vm-delete]" ;;
esac

if [[ "${target}" != "down" ]]; then
  if [[ -z "${status}" ]]; then
    step "Creating the ${VM} VM (first run: downloads Ubuntu and installs Docker)"
    limactl start --name "${VM}" --tty=false ./lima-upf-dpdk.yaml >/dev/null 2>&1 \
      || fail "VM did not start; see ~/.lima/${VM}/ha.stderr.log"
  elif [[ "${status}" != "Running" ]]; then
    step "Starting the ${VM} VM"
    limactl start "${VM}" >/dev/null 2>&1 || fail "VM did not start"
  fi

  # Behind a TLS-inspecting proxy the VM cannot pull images without the proxy's CA.
  if ! vm test -e /etc/upf-dpdk-ca-done; then
    tmp="$(mktemp -d)"
    case "${EXTRA_CA_CERTS}" in
      none) ;;
      auto) if [[ "$(uname)" == "Darwin" ]]; then
              security find-certificate -a -p /Library/Keychains/System.keychain 2>/dev/null \
                | awk -v out="${tmp}/c" '/BEGIN CERT/{n++} {print > (out n ".pem")}'
            fi ;;
      *) [[ -f "${EXTRA_CA_CERTS}" ]] || fail "EXTRA_CA_CERTS: no such file: ${EXTRA_CA_CERTS}"
         awk -v out="${tmp}/c" '/BEGIN CERT/{n++} {print > (out n ".pem")}' "${EXTRA_CA_CERTS}" ;;
    esac
    n=0
    for c in "${tmp}"/c*.pem; do
      [[ -f "${c}" ]] || continue
      openssl x509 -in "${c}" -noout -text 2>/dev/null | grep -q 'CA:TRUE' || continue
      n=$((n + 1))
      openssl x509 -in "${c}" | vm tee "/usr/local/share/ca-certificates/host-extra-ca-${n}.crt" >/dev/null
    done
    rm -rf "${tmp}"
    if (( n > 0 )); then
      step "Trusting ${n} extra CA certificate(s) from this machine inside the VM"
      vm sh -c 'update-ca-certificates >/dev/null 2>&1; systemctl restart docker'
    fi
    vm touch /etc/upf-dpdk-ca-done
  fi

  step "VM: hugepages and NICs handed to DPDK"
  vm grep HugePages_Total /proc/meminfo
  vm cat /run/upf-dpdk/devices || true
  [[ "$(vm cat /run/upf-dpdk/devices | wc -l)" -eq 3 ]] || fail "the VM did not hand three NICs to DPDK"
fi

export DOCKER_HOST="unix://${HOME}/.lima/${VM}/sock/docker.sock"
export COMPOSE_FILE="compose.yaml:${HERE}/compose.dpdk.yaml"
case "${RAN}" in
  ueransim) ;;
  packetrusher)
    # gNB and UE are one process in the "gnb" service; the UE lives in a VRF there.
    COMPOSE_FILE="${COMPOSE_FILE}:${HERE}/compose.packetrusher.yaml"
    export UE_SVC=gnb UE_DEV=val UE_READY='has successfully been configured for UE'
    export UE_RUN='ip vrf exec vrf0000000001' ;;
  *) fail "RAN must be packetrusher or ueransim" ;;
esac

if [[ "${target}" == "down" ]]; then
  [[ "${status}" == "Running" ]] || exit 0
  (cd ../5g-test-open5gs && docker compose down) || true
  (cd ../5g-test-free5gc && docker compose down -v) || true
  docker network rm upf-dpdk-peer >/dev/null 2>&1 || true
  exit 0
fi

for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 1; done
docker network inspect upf-dpdk-peer >/dev/null 2>&1 || docker network create -d ipvlan \
  -o parent=eth0 -o ipvlan_mode=l2 \
  --subnet 10.100.3.0/24 --subnet 10.100.4.0/24 --subnet 10.100.6.0/24 upf-dpdk-peer >/dev/null

[[ "${target}" == "open5gs" ]] && export PR_CONFIG=open5gs || export PR_CONFIG=free5gc
"../5g-test-${target}/run-test.sh"

cd "../5g-test-${target}"
vpp() { docker compose exec -T upf vppctl "$@" </dev/null || true; }
ue() { docker compose exec -T "${UE_SVC:-ue}" "$@" </dev/null; }

step "DPDK interfaces in the UPF"
vpp show dpdk version | head -1
vpp show hardware-interfaces | grep -E '^n[346] |Red Hat Virtio|carrier|pci:'

step "Throughput through the UPF (iperf3 TCP, 10 s each; not a benchmark on a laptop VM)"
ue_ip="$(ue ip -4 -o addr show | awk -v d="^${UE_DEV:-uesimtun}" '$2 ~ d {print $4}' | cut -d/ -f1 | head -1)"
docker compose exec -d dn iperf3 -s
sleep 1
for run in "uplink, 1 stream|" "downlink, 1 stream|-R" "uplink, 4 streams|-P 4" "downlink, 4 streams|-P 4 -R"; do
  vpp clear errors >/dev/null; vpp clear runtime >/dev/null
  # shellcheck disable=SC2086
  rate="$(ue ${UE_RUN:-} iperf3 -c 10.100.6.100 -B "${ue_ip}" -t 10 ${run#*|} \
          | awk '/receiver/ {r=$(NF-2)" "$(NF-1)} END {print r}')"
  drops="$(vpp show errors | awk '/QER MBR/ {print $1}')"
  printf '  %-21s %14s   UPF rate-limiter drops: %s\n' "${run%|*}" "${rate:-failed}" "${drops:-0}"
done
vpp show runtime | grep -E 'vector rates' | sed 's/^ */  last run, VPP /'
docker compose exec -T dn pkill iperf3 </dev/null || true
