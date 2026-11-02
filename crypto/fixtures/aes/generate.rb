require 'json'
root = ARGV.fetch(0)
source = File.read(root + '/tests/toolchain/cryptopkg.meh')
puts source[0...source.index('fn testP256PrivateVector')]
puts <<~'MEH'
fn main()
{
 t = new test.Tester
 t.expect(crypto.AESTestBounds(), "GCM length limits before memory access")
MEH
# Independent big-endian integer addition: cover every final byte, each carry
# boundary and complete wrap without changing the counter's first 96 bits.
counter_values = (0..255).map { |low| 0x12345600 | low }
counter_values += [0xffff, 0xffffff, 0xfffffffe, 0xffffffff]
counter_values.each do |value|
	prefix = '0123456789abcdeffedcba98'
	input = prefix + [value].pack('N').unpack1('H*')
	expected = prefix + [(value + 1) & 0xffffffff].pack('N').unpack1('H*')
	puts " t.expect(crypto.AESTestCounter(hexBytes(\"#{input}\"), hexBytes(\"#{expected}\")), \"GCM inc32 #{value}\")"
end
puts <<~'MEH'
 if crypto.AESTestAvailable() == 0
 {
  t.expect(len(crypto.AESBlockEncrypt(bytes(16), bytes(16))) == 0, "unsupported block")
  t.expect(len(crypto.AESGCMSeal(bytes(16), bytes(12), bytes(0), bytes(0))) == 0, "unsupported seal")
  p, e = crypto.AESGCMOpen(bytes(16), bytes(12), bytes(0), bytes(16))
  t.expect(e != nil and len(p) == 0, "unsupported open")
  t.expect(crypto.AESTestCalls() == 0 and crypto.AESTestWipes() == 0, "unsupported CPU never enters hardware")
  exit(t.summary("AES unsupported CPU"))
 }
MEH
# Independent polynomial arithmetic for primitive known answers.
def gf_byte(a, b)
	out = 0
	8.times do
		out ^= a if b.odd?
		a = (a << 1) ^ (a >= 128 ? 0x11b : 0)
		b >>= 1
	end
	out
end
sbox = (0...256).map do |value|
	inverse = value.zero? ? 0 : (1...256).find { |candidate| gf_byte(value, candidate) == 1 }
	out = inverse
	(1..4).each { |shift| out ^= ((inverse << shift) | (inverse >> (8 - shift))) & 255 }
	out ^ 0x63
end
puts " t.expect(crypto.AESTestSbox(hexBytes(\"#{sbox.pack('C*').unpack1('H*')}\")), \"hardware S-box: all bytes\")"
rng = Random.new(197)
pairs = [[0, 0], [0, (1 << 64)-1], [1, 1], [1 << 63, 1], [1 << 63, 1 << 63], [(1 << 64)-1, (1 << 64)-1]]
26.times { pairs << [rng.rand(1 << 64), rng.rand(1 << 64)] }
pairs.each_with_index do |(a, b), index|
	product = 0
	64.times { |bit| product ^= a << bit unless (b & (1 << bit)).zero? }
	hex_le = ->(value, length) { (0...length).map { |byte| (value >> (byte * 8)) & 255 }.pack('C*').unpack1('H*') }
	puts " t.expect(crypto.AESTestProduct(hexBytes(\"#{hex_le.call(a, 8)}\"), hexBytes(\"#{hex_le.call(b, 8)}\"), hexBytes(\"#{hex_le.call(product, 16)}\")), \"carry-less product #{index}\")"
end
blocks = %w[69c4e0d86a7b0430d8cdb78070b4c55a dda97ca4864cdfe06eaf70a0ec0d7191 8ea2b7ca516745bfeafc49904b496089]
[16, 24, 32].zip(blocks).each do |length, expected|
	key = (0...length).to_a.pack('C*').unpack1('H*')
	puts " t.equalStr(hex(crypto.AESBlockEncrypt(hexBytes(\"#{key}\"), hexBytes(\"00112233445566778899aabbccddeeff\"))), \"#{expected}\", \"AES-#{length*8} FIPS 197\")"
end
test_root = ENV.fetch('MEH_TEST_ROOT', File.expand_path('../../..', __dir__))
corpus_path = File.join(test_root, 'wycheproof/corpus/testvectors_v1/aes_gcm_test.json')
abort("error: extended test checkout missing: #{test_root}; set MEH_TEST_ROOT") unless File.file?(corpus_path)
corpus = JSON.parse(File.read(corpus_path))
corpus.fetch('testGroups').each do |group|
	next unless group['tagSize'] == 128 && group['ivSize'] != 0
	group.fetch('tests').each do |vector|
		id = vector.fetch('tcId')
		args = %w[key iv aad].map { |name| "hexBytes(\"#{vector.fetch(name)}\")" }.join(', ')
		sealed = vector.fetch('ct') + vector.fetch('tag')
		valid = vector.fetch('result') != 'invalid'
		if valid
			puts " s#{id} = crypto.AESGCMSeal(#{args}, hexBytes(\"#{vector.fetch('msg')}\"))"
			puts " t.equalStr(hex(s#{id}), \"#{sealed}\", \"seal #{id}\")"
		end
		puts " p#{id}, e#{id} = crypto.AESGCMOpen(#{args}, hexBytes(\"#{sealed}\"))"
		if valid
			puts " t.expect(e#{id} == nil, \"open #{id}\")"
			puts " t.equalStr(hex(p#{id}), \"#{vector.fetch('msg')}\", \"plaintext #{id}\")"
		else
			puts " t.expect(e#{id} != nil and len(p#{id}) == 0, \"reject #{id}\")"
		end
		puts " t.expect(crypto.AESTestNativeVector(#{args}, hexBytes(\"#{vector.fetch('msg')}\"), hexBytes(\"#{sealed}\"), #{valid}), \"native output/authentication/aliasing #{id}\")"
	end
end
puts <<~'MEH'
 t.expect(len(crypto.AESGCMSeal(bytes(15), bytes(12), bytes(0), bytes(0))) == 0, "invalid key")
 t.expect(len(crypto.AESGCMSeal(bytes(16), bytes(0), bytes(0), bytes(0))) == 0, "empty nonce")
 truncated, truncError = crypto.AESGCMOpen(bytes(16), bytes(12), bytes(0), bytes(15))
 t.expect(truncError != nil and len(truncated) == 0, "truncated ciphertext")
 t.expect(crypto.AESTestCalls() > 0 and crypto.AESTestWipes() > 0, "hardware dispatch and volatile cleanup")
 exit(t.summary("Meh hardware AES/GCM"))
}
MEH
