#!/bin/sh
set -eu
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${MEH_COMPILER:-"$root/mehc/mehc"}
cpu=${MEH_CPU:-generic}
fixture="$test_root/toolchain/fixtures/ennui_svc"
tmpd=$(mktemp -d)
qemu_pid=
cleanup()
{
	if [ -n "$qemu_pid" ]; then kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; fi
	rm -rf "$tmpd"
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$tmpd/ennui"
cp "$root/ennui/ennui.meh" "$tmpd/ennui/ennui.meh"
cp "$fixture/entry.meh" "$fixture/boot.s" "$tmpd/"
"$compiler" build --stdlib "$root/stdlib" "$tmpd/entry.meh" --freestanding -T none/arm64 --cpu="$cpu" \
	--runtime none --linker-script "$fixture/test.ld" --entry _start \
	--format elf,raw -o "$tmpd/test" -F >"$tmpd/build.log" 2>&1 || {
	cat "$tmpd/build.log" >&2
	exit 1
}
"$compiler" emit-ir --stdlib "$root/stdlib" "$tmpd/entry.meh" --freestanding -T none/arm64 --cpu="$cpu" \
	--runtime none -o "$tmpd/entry.ll" -F >"$tmpd/ir.log" 2>&1 || {
	cat "$tmpd/ir.log" >&2
	exit 1
}
llc -O2 -relocation-model=pic -mtriple=aarch64-none-elf -mcpu="$cpu" -filetype=obj \
	"$tmpd/entry.ll" -o "$tmpd/entry.o"
if llvm-readobj --relocations "$tmpd/entry.o" | grep -E 'R_AARCH64_(ADR_PREL_PG_HI21|LDST64_ABS_LO12_NC)' >/dev/null; then
	echo 'ennui_qemu_test: heap code still references a separate data page' >&2
	exit 1
fi
qemu-system-aarch64 -machine virt,virtualization=off -cpu cortex-a76 -m 512M \
	-nographic -monitor none -nic none -kernel "$tmpd/test.img" >"$tmpd/qemu.log" 2>&1 &
qemu_pid=$!
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20
do
	if grep -q '^PASS$' "$tmpd/qemu.log"; then echo 'ennui_qemu_test: ok'; exit 0; fi
	if grep -q '^FAIL$' "$tmpd/qemu.log"; then cat "$tmpd/qemu.log" >&2; exit 1; fi
	if ! kill -0 "$qemu_pid" 2>/dev/null; then cat "$tmpd/qemu.log" >&2; exit 1; fi
	sleep 0.1
done
cat "$tmpd/qemu.log" >&2
exit 1
