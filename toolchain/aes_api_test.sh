#!/bin/sh
# Offline public/native vectors, hardware dispatch and authentication boundaries.
set -eu
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH:-$root/mehc/mehc}}
work=$(mktemp -d "${TMPDIR:-/tmp}/meh-aes-api.XXXXXX")
trap 'rm -rf "$work"' EXIT HUP INT TERM
ruby "$test_root/crypto/fixtures/aes/generate.rb" "$root" > "$work/main.meh"
mkdir "$work/stdlib" "$work/stdlib/crypto"
for entry in "$root"/stdlib/*; do
	[ "$(basename "$entry")" = crypto ] || ln -s "$entry" "$work/stdlib/"
done
cp "$root"/stdlib/crypto/*.meh "$work/stdlib/crypto/"
cp -R "$root/stdlib/crypto/asm" "$work/stdlib/crypto/asm"
cp "$test_root/crypto/fixtures/aes/fixture.meh" "$work/stdlib/crypto/aes_fixture.meh"
# Instrument only the temporary module. Count entry into each hardware leaf,
# and observe the real volatile wipe before its backing allocation is freed.
ruby - "$work/stdlib/crypto" <<'RUBY'
base = ARGV.fetch(0)
p = base + '/aes_hardware.meh'
s = File.read(p).lines.reject { |line| line.start_with?('extern fn meh_aes_') }.join
File.write(p, s)
Dir.glob(base + '/asm/*.s').each do |path|
	s = File.read(path).gsub(/meh_aes_(subbyte|encrypt|product)\b/, 'meh_aes_\1_real')
	File.write(path, s)
end
p = base + '/aes_core.meh'
s = File.read(p).sub('for i = 0; i < length; i += 1 { rawStoreVolatile8(data, i, 0) }',
	'for i = 0; i < length; i += 1 { rawStoreVolatile8(data, i, 0) }' + "\n\taesFixtureObserveWipe(data, length)")
File.write(p, s)
RUBY
set --
if [ -n "${MEH_AES_TARGET:-}" ]; then set -- --target "$MEH_AES_TARGET"; fi
required=${MEH_AES_REQUIRE_HARDWARE:-0}
case "$(uname -s)/$(uname -m)/${MEH_AES_TARGET:-darwin/arm64}" in
	Darwin/arm64/darwin/arm64) required=1 ;;
esac
for mode in hardware unsupported; do
	if [ "$mode" = unsupported ]; then
		for source in "$work"/stdlib/crypto/aes_cpu_*.meh; do
			printf '@mod crypto\nfn cryptoAESHardwareNative() int64 { ret 0 }\n' > "$source"
		done
	fi
	CC="$work/no-c-compiler" CXX="$work/no-cxx-compiler" MEH_CACHE_DIR="$work/cache" \
		"$compiler" build --stdlib "$root/stdlib" "$work/main.meh" --stdlib "$work/stdlib" \
		--runtime full --static-stdlib --static-runtime --force "$@" -o "$work/$mode" \
		>"$work/build-$mode.log" 2>&1 || { cat "$work/build-$mode.log" >&2; exit 1; }
	perl -e 'alarm 60; exec @ARGV' "$work/$mode" >"$work/$mode.log" 2>&1 \
		|| { cat "$work/$mode.log" >&2; exit 1; }
	cat "$work/$mode.log"
	if [ "$mode" = hardware ] && [ "$required" = 1 ]; then
		grep -q '^ok Meh hardware AES/GCM ' "$work/$mode.log" \
			|| { echo 'AES hardware dispatch unexpectedly unavailable' >&2; exit 1; }
	fi
done
echo 'Meh hardware AES/GCM vectors and unsupported-CPU dispatch passed'
