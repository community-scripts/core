#!/usr/bin/env bash
# #19205: an EFI disk made with pvesm alloc stays zero-filled when attached, and
# OVMF's 4M Secure Boot build faults on it. Proxmox has to allocate it itself.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^vm_alloc_efi_disk[(][)] [{]/,/^}/' "$CORE_DIR/pve/vm-core.func")"

passed=0 failed=0
expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

qm() {
  case "$1" in
  set) QM_SET="$*"; return "${QM_SET_RC:-0}" ;;
  config) printf 'boot: order=scsi0\nefidisk0: %s,efitype=4m,size=4M\nname: t\n' "$VOLID" ;;
  esac
}
pvesm() { PVESM_CALLED=1; }

VMID=112
PVESM_CALLED=0

STORAGE=local-btrfs FORMAT=",efitype=4m" VOLID="local-btrfs:112/vm-112-disk-0.raw"
DISK0_REF="local-btrfs:112/vm-112-disk-0.raw"
vm_alloc_efi_disk "vm-112-disk-0.raw"
expect "btrfs: Proxmox allocates it, raw, 4M firmware" "set 112 -efidisk0 local-btrfs:1,format=raw,efitype=4m" "$QM_SET"
expect "and the script keeps the volume Proxmox made" "local-btrfs:112/vm-112-disk-0.raw" "$DISK0_REF"

STORAGE=local FORMAT="" VOLID="local:112/vm-112-disk-0.qcow2"
vm_alloc_efi_disk "vm-112-disk-0.qcow2"
expect "dir: qcow2, legacy firmware" "set 112 -efidisk0 local:1,format=qcow2" "$QM_SET"

STORAGE=local-lvm FORMAT=",efitype=4m" VOLID="local-lvm:vm-112-disk-0"
DISK0="vm-112-disk-0"
vm_alloc_efi_disk
expect "block storage: no format, DISK0 by default" "set 112 -efidisk0 local-lvm:1,efitype=4m" "$QM_SET"
expect "DISK0_REF from the config" "local-lvm:vm-112-disk-0" "$DISK0_REF"

STORAGE=zfs FORMAT="" VOLID="zfs:vm-112-disk-1"
vm_alloc_efi_disk "vm-112-disk-0"
expect "a name other than the one computed is followed" "zfs:vm-112-disk-1" "$DISK0_REF"
expect "pvesm alloc is never used" 0 "$PVESM_CALLED"

DISK0_REF="before"
if QM_SET_RC=255 vm_alloc_efi_disk "vm-112-disk-0"; then rc=0; else rc=$?; fi
expect "a failed qm set is passed on, even where errexit is off" 255 "$rc"
expect "and DISK0_REF is left alone" "before" "$DISK0_REF"

echo "passed=${passed} failed=${failed}"
((failed == 0))
