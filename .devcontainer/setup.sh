#!/usr/bin/env bash
# One-time environment setup for the ember Codespace.
# Safe to re-run: bash .devcontainer/setup.sh
set -euo pipefail

FC_VERSION="v1.18.0"   # pin: snapshots are tied to the Firecracker version
ARCH="$(uname -m)"     # x86_64 in Codespaces

echo "==> Installing system packages"
sudo apt-get update -y
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  build-essential gcc make pkg-config \
  iproute2 iptables nftables iputils-ping dnsutils \
  e2fsprogs xfsprogs acl \
  socat jq curl ca-certificates tmux strace \
  vmtouch bpftrace \
  protobuf-compiler \
  python3 python3-pip

echo "==> Installing Firecracker ${FC_VERSION}"
tmp="$(mktemp -d)"
base="https://github.com/firecracker-microvm/firecracker/releases/download/${FC_VERSION}"
tgz="firecracker-${FC_VERSION}-${ARCH}.tgz"
curl -fsSL -o "${tmp}/${tgz}" "${base}/${tgz}"
curl -fsSL -o "${tmp}/${tgz}.sha256.txt" "${base}/${tgz}.sha256.txt"
(cd "${tmp}" && sha256sum -c "${tgz}.sha256.txt")
tar -xzf "${tmp}/${tgz}" -C "${tmp}"
rel="${tmp}/release-${FC_VERSION}-${ARCH}"
sudo install -m 0755 "${rel}/firecracker-${FC_VERSION}-${ARCH}" /usr/local/bin/firecracker
sudo install -m 0755 "${rel}/jailer-${FC_VERSION}-${ARCH}"      /usr/local/bin/jailer
rm -rf "${tmp}"
firecracker --version | head -1

echo "==> Installing Go tools (protobuf/gRPC codegen)"
if command -v go >/dev/null; then
  go install google.golang.org/protobuf/cmd/protoc-gen-go@latest
  go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@latest
fi

echo "==> Fixing /dev/kvm permissions"
sudo chmod 666 /dev/kvm || echo "WARN: /dev/kvm not present"

echo
echo "Setup done. Run: scripts/check-env.sh"
