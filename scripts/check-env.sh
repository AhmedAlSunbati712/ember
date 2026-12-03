#!/usr/bin/env bash
# Checks that this machine can do everything the ember readings need.
# Usage: scripts/check-env.sh
set -uo pipefail

pass=0; fail=0; warn=0
ok()   { printf '  \033[32mPASS\033[0m  %s\n' "$1"; pass=$((pass+1)); }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; fail=$((fail+1)); }
meh()  { printf '  \033[33mWARN\033[0m  %s\n' "$1"; warn=$((warn+1)); }

work="$(mktemp -d)"
cleanup() {
  sudo umount "${work}/xfs" 2>/dev/null
  sudo ip netns del ember-check 2>/dev/null
  sudo ip link del ember-tap0 2>/dev/null
  sudo rmdir /sys/fs/cgroup/ember-check 2>/dev/null
  rm -rf "${work}"
}
trap cleanup EXIT

echo "== Machine"
echo "  $(nproc) vCPU, $(free -g | awk '/Mem:/{print $2}') GB RAM, $(df -h /workspaces 2>/dev/null | awk 'NR==2{print $4}') free on /workspaces"

echo "== Virtualization"
if [ -e /dev/kvm ]; then ok "/dev/kvm exists"; else bad "/dev/kvm missing"; fi
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then ok "/dev/kvm readable+writable"; else bad "/dev/kvm permissions (run: sudo chmod 666 /dev/kvm)"; fi

cat > "${work}/kvm_hello.c" <<'EOF'
#include <fcntl.h>
#include <linux/kvm.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
int main(void){
  const uint8_t code[]={0xba,0xf8,0x03,0x00,0xd8,0x04,'0',0xee,0xb0,'\n',0xee,0xf4};
  int kvm=open("/dev/kvm",O_RDWR|O_CLOEXEC); if(kvm<0) return 1;
  int vm=ioctl(kvm,KVM_CREATE_VM,0UL); if(vm<0) return 2;
  uint8_t*mem=mmap(NULL,0x1000,PROT_READ|PROT_WRITE,MAP_SHARED|MAP_ANONYMOUS,-1,0);
  memcpy(mem,code,sizeof code);
  struct kvm_userspace_memory_region r={.slot=0,.guest_phys_addr=0x1000,.memory_size=0x1000,.userspace_addr=(uint64_t)mem};
  if(ioctl(vm,KVM_SET_USER_MEMORY_REGION,&r)<0) return 3;
  int cpu=ioctl(vm,KVM_CREATE_VCPU,0UL); if(cpu<0) return 4;
  int sz=ioctl(kvm,KVM_GET_VCPU_MMAP_SIZE,NULL);
  struct kvm_run*run=mmap(NULL,sz,PROT_READ|PROT_WRITE,MAP_SHARED,cpu,0);
  struct kvm_sregs s; ioctl(cpu,KVM_GET_SREGS,&s); s.cs.base=0; s.cs.selector=0; ioctl(cpu,KVM_SET_SREGS,&s);
  struct kvm_regs g={.rip=0x1000,.rax=2,.rbx=2,.rflags=2}; ioctl(cpu,KVM_SET_REGS,&g);
  for(;;){ if(ioctl(cpu,KVM_RUN,NULL)<0) return 5;
    if(run->exit_reason==KVM_EXIT_HLT){ puts("HLT"); return 0; }
    if(run->exit_reason==KVM_EXIT_IO) putchar(*(((char*)run)+run->io.data_offset));
    else return 6; }
}
EOF
if gcc -o "${work}/kvm_hello" "${work}/kvm_hello.c" 2>/dev/null; then
  out="$("${work}/kvm_hello" 2>&1 | tr '\n' ' ')"
  if [ "${out}" = "4 HLT " ]; then ok "KVM runs a guest (2+2=4)"; else bad "KVM guest run failed (got: ${out})"; fi
else
  bad "could not compile KVM test (is gcc installed?)"
fi

if command -v firecracker >/dev/null; then ok "firecracker: $(firecracker --version 2>/dev/null | head -1)"; else bad "firecracker not installed (run: bash .devcontainer/setup.sh)"; fi
if command -v jailer >/dev/null; then ok "jailer installed"; else bad "jailer not installed"; fi

echo "== Networking"
if sudo ip netns add ember-check 2>/dev/null; then ok "network namespaces"; else bad "cannot create network namespace"; fi
if sudo ip tuntap add dev ember-tap0 mode tap 2>/dev/null; then ok "tap devices"; else bad "cannot create tap device"; fi
if sudo ip link add ember-vh type veth peer name ember-vn 2>/dev/null; then ok "veth pairs"; sudo ip link del ember-vh; else bad "cannot create veth pair"; fi
if sudo nft list ruleset >/dev/null 2>&1; then ok "nftables"; else bad "nftables not usable"; fi

echo "== cgroups v2"
if [ "$(stat -fc %T /sys/fs/cgroup)" = "cgroup2fs" ]; then ok "cgroup v2 mounted"; else bad "cgroup v2 not mounted"; fi
if sudo mkdir /sys/fs/cgroup/ember-check 2>/dev/null; then
  ok "can create cgroups"
  if [ -e /sys/fs/cgroup/ember-check/memory.max ] && [ -e /sys/fs/cgroup/ember-check/cpu.max ]; then
    ok "cpu + memory controllers available in child cgroups"
  else
    meh "cpu/memory controllers not enabled for child cgroups (reading 03 exercises show the fix)"
  fi
else
  bad "cannot create cgroups"
fi

echo "== Storage"
mkdir -p "${work}/xfs"
truncate -s 1G "${work}/xfs.img"
if mkfs.xfs -q "${work}/xfs.img" 2>/dev/null && sudo mount -o loop "${work}/xfs.img" "${work}/xfs" 2>/dev/null; then
  ok "XFS on a loop device"
  sudo dd if=/dev/zero of="${work}/xfs/a" bs=1M count=8 status=none
  if sudo cp --reflink=always "${work}/xfs/a" "${work}/xfs/b" 2>/dev/null; then ok "reflink copies"; else meh "reflink copy failed"; fi
else
  meh "cannot mount XFS loop device (reading 03 storage exercises will use a fallback)"
fi

echo "== Tools"
for t in go protoc socat jq vmtouch bpftrace strace; do
  if command -v "$t" >/dev/null; then ok "$t"; else meh "$t not found"; fi
done

echo
echo "Result: ${pass} passed, ${warn} warnings, ${fail} failed"
[ "${fail}" -eq 0 ]
