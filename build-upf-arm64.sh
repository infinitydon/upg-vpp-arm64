#!/usr/bin/env bash
#
# Build Travelping UPF (upg-vpp) as a linux/arm64 container image.
#
#   ./build-upf-arm64.sh              # latest stable release tag
#   ./build-upf-arm64.sh v2.0.0       # a specific tag
#   ./build-upf-arm64.sh master       # a branch or commit
#
# Environment:
#   BUILD_TYPE   release (default) | debug
#   IMAGE_REPO   image name to produce          (default: upg-vpp)
#   PUSH         y = docker push the result     (default: n)
#   WORK_DIR     where the sources are kept     (default: ./src next to this script)
#   UPG_GIT_URL  upstream repository
#   UPF_PATCHES  directory of *.patch files applied to the upg-vpp checkout
#                (default: ./patches next to this script - PFCP interop fixes
#                needed with Open5GS, see patches/README.md). A patch that is
#                already in the checked-out release is skipped; one that no
#                longer applies stops the build.
#                  none  build unmodified upstream sources; the image tag then
#                        gets the suffix -stock
#   TAG_SUFFIX   appended to the image tag (default: empty, or -stock with
#                UPF_PATCHES=none)
#   VPP_CACHE_LINE_SIZE  cache line size VPP is built for (default: 64)
#   EXTRA_CA_CERTS  extra CA certificates for the build environment, needed
#                behind a TLS-inspecting proxy:
#                  auto  (default) on macOS, the CA certificates an admin
#                        installed in the System keychain; nothing elsewhere
#                  none  do not add any
#                  PATH  a PEM file
#                They go into the local builder/dev images only, never into
#                the final UPF image.
#
# Upstream only supports x86-64. This script checks out the requested ref,
# applies a small set of pattern-based portability fix-ups (listed in
# apply_arm64_fixups below), and then runs the same image builds as upstream's `make image`.
# Nothing is forked, so new releases build the same way; if upstream adds
# new x86-only bits, the verification step fails and names the file.
#
set -euo pipefail

REF="${1:-latest}"
BUILD_TYPE="${BUILD_TYPE:-release}"
IMAGE_REPO="${IMAGE_REPO:-upg-vpp}"
PUSH="${PUSH:-n}"
EXTRA_CA_CERTS="${EXTRA_CA_CERTS:-auto}"
UPF_PATCHES="${UPF_PATCHES:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/patches}"
if [[ "${UPF_PATCHES}" == "none" ]]; then
  UPF_PATCHES=""
  TAG_SUFFIX="${TAG_SUFFIX--stock}"
else
  [[ -d "${UPF_PATCHES}" ]] || { echo "ERROR: UPF_PATCHES: no such directory: ${UPF_PATCHES} (use UPF_PATCHES=none for an unpatched build)" >&2; exit 1; }
  UPF_PATCHES="$(cd "${UPF_PATCHES}" && pwd)"
  TAG_SUFFIX="${TAG_SUFFIX:-}"
fi
# VPP defaults to a 128-byte cache line on aarch64, but the UPF plugin asserts
# the structure sizes it has on x86 (64-byte lines). 64 is also what Neoverse,
# Graviton, Ampere and Apple cores actually have.
VPP_CACHE_LINE_SIZE="${VPP_CACHE_LINE_SIZE:-64}"
UPG_GIT_URL="${UPG_GIT_URL:-https://github.com/travelping/upg-vpp.git}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${WORK_DIR:-${SCRIPT_DIR}/src}"
SRC="${WORK_DIR}/upg-vpp"

# VPP's own baseline for aarch64 (src/cmake/cpu.cmake); the plugin must match
# it because both sides inline the same crc32-based hash functions.
ARM_MARCH_FLAGS="${ARM_MARCH_FLAGS:--march=armv8-a+crc}"

# Upstream references the fpp-vpp submodule over SSH; use HTTPS everywhere.
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="url.https://github.com/.insteadOf"
export GIT_CONFIG_VALUE_0="git@github.com:"

export DOCKER_DEFAULT_PLATFORM=linux/arm64
export DOCKER_BUILDKIT=1

log() { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

case "${BUILD_TYPE}" in release|debug) ;; *) die "BUILD_TYPE must be release or debug" ;; esac

server_arch="$(docker version --format '{{.Server.Arch}}' 2>/dev/null)" \
  || die "Docker is not reachable (is OrbStack running?)"
if [[ "${server_arch}" != "arm64" && "${server_arch}" != "aarch64" ]]; then
  log "Docker server is ${server_arch}; building arm64 under emulation (slow)"
fi

# --- resolve the ref ---------------------------------------------------------
if [[ "${REF}" == "latest" ]]; then
  REF="$(git ls-remote --tags --refs "${UPG_GIT_URL}" \
          | sed 's#.*refs/tags/##' \
          | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
          | sort -t. -k1.2,1n -k2,2n -k3,3n | tail -1)"
  [[ -n "${REF}" ]] || die "could not determine the latest stable tag"
  log "Latest stable release is ${REF}"
fi

# --- fetch sources -----------------------------------------------------------
mkdir -p "${WORK_DIR}"
if [[ ! -d "${SRC}/.git" ]]; then
  log "Cloning ${UPG_GIT_URL}"
  git clone --quiet "${UPG_GIT_URL}" "${SRC}"
fi
cd "${SRC}"
git fetch --quiet --tags --force origin
git fetch --quiet origin '+refs/heads/*:refs/remotes/origin/*'

# Drop fix-ups from a previous run before switching versions.
git checkout --quiet -- .
if [[ -e vpp-base/.git ]]; then git -C vpp-base checkout --quiet -- .; fi

if git rev-parse -q --verify "refs/remotes/origin/${REF}" >/dev/null; then
  git checkout --quiet --detach "origin/${REF}"
else
  git checkout --quiet --detach "${REF}"
fi
git submodule update --quiet --init --recursive
git -C vpp-base checkout --quiet -- .
log "upg-vpp at $(git describe --tags --always) ($(git rev-parse --short HEAD))"

# --- arm64 fix-ups -----------------------------------------------------------
# Files that take part in the build (the VPP checkout itself is handled via
# the patch series, which is applied on top of pristine upstream VPP).
build_files() {
  {
    git ls-files
    git -C vpp-base ls-files | sed 's#^#vpp-base/#'
  } | grep -E '(Dockerfile[^/]*|\.Dockerfile|CMakeLists\.txt|\.cmake|\.patch|\.sh|Makefile)$' \
    | grep -v -E '^(\.github|vpp-base/\.github)/' \
    | grep -v -E '^upf-plugin/hack/images/'
}

apply_arm64_fixups() {
  local f n=0
  while IFS= read -r f; do
    [[ -f "${f}" ]] || continue
    local before; before="$(cksum < "${f}")"
    if [[ "${f}" == *.patch ]]; then
      # Patches for VPP: only touch added lines, so they still apply cleanly.
      perl -pi -e 's/\blibhyperscan-dev\b/libvectorscan-dev/g if /^\+/' "${f}"
      # ...and the x86_64-only guard Travelping puts around that dependency.
      perl -0pi -e 's/^\+ifeq \(\$\(MACHINE\),x86_64\)\n(\+DEB_DEPENDS \+= libvectorscan-dev)/+ifneq (\$(filter x86_64 aarch64,\$(MACHINE)),)\n$1/mg' "${f}"
    else
      ARM_MARCH_FLAGS="${ARM_MARCH_FLAGS}" perl -pi -e '
        # 1. Intel Hyperscan is x86-only; Vectorscan is the API-compatible
        #    port (same libhs.so / hs/hs.h), packaged for Ubuntu arm64.
        s/\blibhyperscan-dev\b/libvectorscan-dev/g;
        s/\blibhyperscan5\b/libvectorscan5/g;
        # 2. x86 compiler tuning in the plugin build.
        s/-march=corei7(\s+-mtune=corei7-avx)?/$ENV{ARM_MARCH_FLAGS}/g;
        # 3. Debian multiarch library paths.
        s/x86_64-linux-gnu/aarch64-linux-gnu/g;
      ' "${f}"
    fi
    if [[ "$(cksum < "${f}")" != "${before}" ]]; then
      log "  patched ${f}"
      n=$((n + 1))
    fi
  done < <(build_files)
  log "Applied arm64 fix-ups to ${n} file(s)"
}

verify_no_x86_leftovers() {
  local hits
  hits="$(
    { build_files | grep -v '\.patch$' | tr '\n' '\0' \
        | xargs -0 grep -n -I -E -e '-m(arch|tune)=(corei7|x86|haswell|skylake|native)|-m(sse|avx)[0-9a-z.]*|libhyperscan|x86_64-linux-gnu|linux-amd64|/amd64/' 2>/dev/null
      build_files | grep '\.patch$' | tr '\n' '\0' \
        | xargs -0 grep -n -I -E -e '^\+.*libhyperscan-dev' 2>/dev/null
    } || true)"
  if [[ -n "${hits}" ]]; then
    printf '%s\n' "${hits}" >&2
    die "x86-only build settings remain (see above). This release needs a new fix-up in apply_arm64_fixups."
  fi
}

log "Applying arm64 fix-ups"
apply_arm64_fixups

# 4. Cache line size: pass it to VPP's cmake through the base Dockerfile.
if ! grep -q 'VPP_CACHE_LINE_SIZE' vpp-base/Dockerfile; then
  CLS="${VPP_CACHE_LINE_SIZE}" perl -pi -e \
    's/VPP_EXTRA_CMAKE_ARGS="\$\{args\}"/VPP_EXTRA_CMAKE_ARGS="\${args} -DVPP_CACHE_LINE_SIZE=$ENV{CLS}"/' vpp-base/Dockerfile
  grep -q "DVPP_CACHE_LINE_SIZE=${VPP_CACHE_LINE_SIZE}" vpp-base/Dockerfile \
    || die "could not set VPP_CACHE_LINE_SIZE in vpp-base/Dockerfile (upstream changed how cmake args are passed)"
  log "  VPP cache line size set to ${VPP_CACHE_LINE_SIZE}"
fi
verify_no_x86_leftovers

# --- source patches -----------------------------------------------------------
applied_patches=""
if [[ -n "${UPF_PATCHES}" ]]; then
  for pf in "${UPF_PATCHES}"/*.patch; do
    [[ -f "${pf}" ]] || die "no *.patch files in ${UPF_PATCHES} (use UPF_PATCHES=none for an unpatched build)"
    name="$(basename "${pf}" .patch)"
    if git apply --check --whitespace=nowarn "${pf}" 2>/dev/null; then
      git apply --whitespace=nowarn "${pf}"
      applied_patches="${applied_patches:+${applied_patches},}${name}"
      log "  applied ${name}"
    elif git apply --check --reverse --whitespace=nowarn "${pf}" 2>/dev/null; then
      log "  skipped ${name}: this release already contains it"
    else
      die "patch ${name} does not apply to $(git describe --tags --always). Check whether this release still needs it, then update or remove ${pf}, or build with UPF_PATCHES=none."
    fi
  done
fi

# --- prepare the patched VPP tree --------------------------------------------
# vpp-base/vpp is a generated checkout (upstream VPP + Travelping patches).
# Regenerate it whenever the fpp-vpp revision or our fix-ups change.
stamp="$(git -C vpp-base rev-parse HEAD) $(cat vpp-base/vpp-patches/*.patch | cksum)"
if [[ ! -f "${WORK_DIR}/.vpp-stamp" || "$(cat "${WORK_DIR}/.vpp-stamp")" != "${stamp}" ]]; then
  log "Preparing VPP sources ($(grep -E '^VPP_(BRANCH|COMMIT)=' vpp-base/vpp.spec | tr '\n' ' '))"
  (cd vpp-base && build/update-vpp.sh)
  dupes="$(git -C vpp-base/vpp ls-files | tr '[:upper:]' '[:lower:]' | sort | uniq -d | head -5)"
  [[ -z "${dupes}" ]] || die "VPP has paths differing only by case; use a case-sensitive WORK_DIR: ${dupes}"
  printf '%s\n' "${stamp}" > "${WORK_DIR}/.vpp-stamp"
else
  log "VPP sources already prepared"
fi

# VPP's aarch64 external deps include Marvell's octeon-roc, used only by the
# dev_octeon plugin on the octeon10 platform. Its pinned tarball checksum no
# longer matches what GitHub serves, so leave it out.
if grep -q 'octeon-roc-install' vpp-base/vpp/build/external/Makefile 2>/dev/null; then
  perl -pi -e 's/\s*\$\(if \$\(AARCH64\),\s*octeon-roc-install\)//' vpp-base/vpp/build/external/Makefile
  if grep -q '^install:.*octeon-roc-install' vpp-base/vpp/build/external/Makefile; then
    die "could not drop octeon-roc from vpp/build/external/Makefile"
  fi
  log "  skipping Marvell octeon-roc external dependency"
fi

# --- build -------------------------------------------------------------------
# These are the same four builds upstream's `make image` performs; they are
# run directly because upstream's helper scripts need bash >= 4.4 and a path
# without spaces, neither of which macOS guarantees.
log "Building images (BUILD_TYPE=${BUILD_TYPE}); the first run takes a while"

# Versions, as computed by upstream build/get-git-version.sh and
# build/get-project-version.sh.
pkg_ver="$(git describe --long --tags --abbrev=8 --match='v*' HEAD 2>/dev/null || echo v0.0.0-0-g0)"
bin_ver="$(printf '%s' "${pkg_ver}" | sed -E 's/-g([0-9a-f]{8})$/+\1/')"
printf '#ifndef UPG_VERSION\n#define UPG_VERSION "%s"\n#endif\n' "${bin_ver}" > upf-plugin/upf/version.h

builder_image="${IMAGE_REPO}-builder:local"
base_image="${IMAGE_REPO}-base:local"
version_tag="$(git describe --tags --always | tr '/+' '--')"
final="${IMAGE_REPO}:${version_tag}_${BUILD_TYPE}${TAG_SUFFIX}"

# Optional extra CAs: wrap the builder's base image in one that carries them.
ca_pem="${WORK_DIR}/extra-ca/extra-ca.crt"
rm -rf "${WORK_DIR}/extra-ca"; mkdir -p "${WORK_DIR}/extra-ca"
case "${EXTRA_CA_CERTS}" in
  none) ;;
  auto)
    if [[ "$(uname)" == "Darwin" ]]; then
      # Keep only real CA certificates (basicConstraints CA:TRUE).
      security find-certificate -a -p /Library/Keychains/System.keychain 2>/dev/null \
        | awk -v out="${WORK_DIR}/extra-ca/c" '/BEGIN CERT/{n++} {print > (out n ".pem")}'
      for c in "${WORK_DIR}"/extra-ca/c*.pem; do
        [[ -f "${c}" ]] || continue
        if openssl x509 -in "${c}" -noout -text 2>/dev/null | grep -q 'CA:TRUE'; then
          log "  trusting CA in build environment: $(openssl x509 -in "${c}" -noout -subject | sed 's/^subject= *//')"
          openssl x509 -in "${c}" >> "${ca_pem}"
        fi
        rm -f "${c}"
      done
    fi ;;
  *) [[ -f "${EXTRA_CA_CERTS}" ]] || die "EXTRA_CA_CERTS: no such file: ${EXTRA_CA_CERTS}"
     cp "${EXTRA_CA_CERTS}" "${ca_pem}" ;;
esac
if [[ -s "${ca_pem}" ]]; then
  builder_base="$(awk 'toupper($1)=="FROM"{print $2; exit}' vpp-base/vpp-builder.Dockerfile)"
  ca_base="${IMAGE_REPO}-builder-base:local"
  log "Adding extra CA certificates on top of ${builder_base} -> ${ca_base}"
  # One certificate per file, as update-ca-certificates expects.
  awk -v out="${WORK_DIR}/extra-ca/extra-ca-" '/BEGIN CERT/{n++} {print > (out n ".crt")}' "${ca_pem}"
  rm -f "${ca_pem}"
  printf 'FROM %s\nCOPY *.crt /usr/local/share/ca-certificates/\n' "${builder_base}" \
    | docker build -q -t "${ca_base}" -f - "${WORK_DIR}/extra-ca" >/dev/null
  BASE="${builder_base}" NEW="${ca_base}" perl -pi -e \
    'if (!$done && /^FROM\s+\Q$ENV{BASE}\E/i) { s/\Q$ENV{BASE}\E/$ENV{NEW}/; $done = 1 }' \
    vpp-base/vpp-builder.Dockerfile
fi

log "[1/4] VPP build environment -> ${builder_image}"
docker build -t "${builder_image}" -f vpp-base/vpp-builder.Dockerfile vpp-base

docker run --rm --entrypoint sh "${builder_image}" -c 'test -f /usr/include/hs/hs.h' \
  || die "the build environment has no Hyperscan/Vectorscan headers (hs/hs.h); the UPF plugin cannot be built"

# The octeon-roc change only matters for the build environment. Restore the
# VPP tree so VPP itself is compiled from unmodified sources and does not
# report a "-dirty" version.
git -C vpp-base/vpp checkout --quiet -- build/external/Makefile
[[ -z "$(git -C vpp-base/vpp status --porcelain)" ]] || die "VPP source tree has unexpected local changes"

log "[2/4] VPP (dev) -> ${base_image}_dev_${BUILD_TYPE}"
docker build -t "${base_image}_dev_${BUILD_TYPE}" --target dev-stage \
  --build-arg BUILDER_IMAGE="${builder_image}" --build-arg BUILD_TYPE="${BUILD_TYPE}" vpp-base

log "[3/4] VPP (runtime) -> ${base_image}_${BUILD_TYPE}"
docker build -t "${base_image}_${BUILD_TYPE}" --target final-stage \
  --build-arg BUILDER_IMAGE="${builder_image}" --build-arg BUILD_TYPE="${BUILD_TYPE}" vpp-base

log "[4/4] UPF plugin ${bin_ver} -> ${final}"
docker build -t "${final}" --target final-stage \
  --label "arm64-build.source-patches=${applied_patches:-none}" \
  --build-arg VER="${pkg_ver}" --build-arg BUILD_TYPE="${BUILD_TYPE}" \
  --build-arg BASE="${base_image}_${BUILD_TYPE}" \
  --build-arg DEVBASE="${base_image}_dev_${BUILD_TYPE}" upf-plugin

arch="$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "${final}")"
[[ "${arch}" == "linux/arm64" ]] || die "built image is ${arch}, expected linux/arm64"

# The extra CAs must stay in the build environment. Inspect the image's own
# filesystem (not a running container: OrbStack injects its CA at run time).
cid="$(docker create "${final}")"
extra="$(docker export "${cid}" | tar -tf - 2>/dev/null | grep -c -E '^(\./)?usr/local/share/ca-certificates/.+' || true)"
docker rm "${cid}" >/dev/null
[[ "${extra}" -eq 0 ]] || die "final image unexpectedly contains extra CA certificates"

if [[ "${PUSH}" == "y" ]]; then
  log "Pushing ${final}"
  docker push "${final}"
fi

log "Done: ${final} (${arch})"
