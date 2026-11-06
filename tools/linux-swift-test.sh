#!/bin/bash
# Run the GenStationCore package tests on Linux (e.g. a Claude Code cloud session with no Mac).
#
# The package targets macOS/iOS and uses a few Apple-only APIs (CryptoKit SHA-256, ImageIO, Darwin,
# URLSession types that live in FoundationNetworking on Linux). This script copies the package into
# a temporary mirror of the repository layout and applies Linux-only shims THERE; the repository is
# never modified. App sources are symlinked so the source-scanning tests still read them.
#
# Known differences from a macOS run (documented 2026-11-05, Swift 6.0.3 on Ubuntu 24.04):
#   * AgentSpendingThresholdTests is removed: Linux test discovery cannot call its @MainActor methods.
#   * ComfyUIEndpointsTests.testAnUnparseableHostYieldsNil and
#     ComfyUIServerProfileTests.testAddressNormalizationPreservesProxyPathAndRejectsEmbeddedSecrets
#     fail because Linux Foundation's URL parser accepts "http://" with an empty host.
#   * JSON numbers compared via NSDictionary/AnyObject.isEqual are replaced with a number-aware
#     comparison (_shimEq); on Linux a parsed NSNumber never equals a Swift Int that way.
# Anything else that fails is real. macOS (`cd Packages/GenStationCore && swift test`) remains the
# reference run.
#
# Usage:  tools/linux-swift-test.sh /path/to/swift-toolchain/usr/bin/swift [workdir]
# Toolchain: https://download.swift.org/swift-6.0.3-release/ubuntu2404/swift-6.0.3-RELEASE/swift-6.0.3-RELEASE-ubuntu24.04.tar.gz
set -euo pipefail
SWIFT=${1:?path to the swift binary}
REPO=$(cd "$(dirname "$0")/.." && pwd)
WORK=${2:-$(mktemp -d)}
M=$WORK/mirror; P=$M/Packages/GenStationCore
mkdir -p "$M/Packages"
for d in GenStation tools docs; do ln -sfn "$REPO/$d" "$M/$d"; done
rm -rf "$P"; mkdir -p "$P"; cp -r "$REPO/Packages/GenStationCore/." "$P/"
rm -rf "$P/.build"
apply_shims() {
local P=$1
mkdir -p $P/Sources/CryptoKit
cat > $P/Sources/CryptoKit/SHA256.swift <<'SW'
import Foundation
public struct SHA256Digest: Sequence { let bytes: [UInt8]; public func makeIterator() -> IndexingIterator<[UInt8]> { bytes.makeIterator() } }
public enum SHA256 {
    static let k: [UInt32] = [0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2]
    public static func hash<D: DataProtocol>(data: D) -> SHA256Digest {
        var m = [UInt8](data); let ml = UInt64(m.count) * 8; m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8((ml >> (UInt64(i) * 8)) & 0xff)) }
        var h: [UInt32] = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19]
        func r(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for c in stride(from: 0, to: m.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 { w[i] = (0..<4).reduce(0) { ($0 << 8) | UInt32(m[c + i*4 + $1]) } }
            for i in 16..<64 { let s0 = r(w[i-15],7) ^ r(w[i-15],18) ^ (w[i-15] >> 3); let s1 = r(w[i-2],17) ^ r(w[i-2],19) ^ (w[i-2] >> 10); w[i] = w[i-16] &+ s0 &+ w[i-7] &+ s1 }
            var (a,b,cc,d,e,f,g,hh) = (h[0],h[1],h[2],h[3],h[4],h[5],h[6],h[7])
            for i in 0..<64 { let S1 = r(e,6) ^ r(e,11) ^ r(e,25); let ch = (e & f) ^ (~e & g); let t1 = hh &+ S1 &+ ch &+ k[i] &+ w[i]; let S0 = r(a,2) ^ r(a,13) ^ r(a,22); let mj = (a & b) ^ (a & cc) ^ (b & cc); let t2 = S0 &+ mj; hh = g; g = f; f = e; e = d &+ t1; d = cc; cc = b; b = a; a = t1 &+ t2 }
            h[0] &+= a; h[1] &+= b; h[2] &+= cc; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        return SHA256Digest(bytes: h.flatMap { v in (0..<4).map { UInt8((v >> (24 - UInt32($0) * 8)) & 0xff) } })
    }
}
SW
python3 - "$P" <<'PY'
import sys,re,pathlib
p=pathlib.Path(sys.argv[1])
pk=p/'Package.swift'; s=pk.read_text()
s=s.replace('.target(name: "GenStationCore"),','.target(name: "CryptoKit"),\n        .target(name: "GenStationCore", dependencies: ["CryptoKit"]),')
pk.write_text(s)
d=p/'Sources/GenStationCore/DemoSeed.swift'; t=d.read_text()
t=t.replace('import ImageIO\n','')
t=re.sub(r'guard let image = CGImageSourceCreateWithData.*?else \{ throw AgentImageError\("Seed media is not a readable image: \\\(relative\)"\) \}','_ = bytes',t,flags=re.S)
d.write_text(t)
for f in p.rglob('*.swift'):
    t=f.read_text()
    if 'import Darwin' in t: f.write_text(t.replace('import Darwin','import Glibc'))
PY
python3 - "$P" <<'PY'
import sys,pathlib
for f in pathlib.Path(sys.argv[1]).rglob('*.swift'):
    t=f.read_text()
    if 'import Foundation\n' in t and 'import FoundationNetworking' not in t:
        f.write_text(t.replace('import Foundation\n','import Foundation\n#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n',1))
PY
python3 - "$P" <<'PY'
import sys,pathlib,re
root=pathlib.Path(sys.argv[1])
for f in root.rglob('*.swift'):
    t=f.read_text(); o=t
    t=re.sub(r'\(([^()]+?) as AnyObject\)\.isEqual\(([^()]+?)\)', r'_shimEq(\1, \2)', t)
    t=t.replace('session.bytes(for: request)','session.data(for: request)').replace('for try await byte in bytes','for byte in bytes')
    if t!=o: f.write_text(t)
PY
python3 - "$P" <<'PY'
import sys,pathlib
for f in pathlib.Path(sys.argv[1]).joinpath('Tests').rglob('*.swift'):
    t=f.read_text()
    if 'import XCTest\n' in t and 'import FoundationNetworking' not in t:
        f.write_text(t.replace('import XCTest\n','import XCTest\n#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n',1))
PY
sed -i "0,/^import Foundation$/s//import Foundation\nimport CoreFoundation/" $P/Tests/GenStationCoreTests/AIMLSchemaFixture.swift
rm -f $P/Tests/GenStationCoreTests/AgentSpendingThresholdTests.swift
cat > $P/Sources/GenStationCore/_LinuxShim.swift <<'SW'
import Foundation
private func _num(_ v: Any) -> Double? {
    if v is Bool { return nil }
    if let i = v as? Int { return Double(i) }; if let d = v as? Double { return d }
    if let n = v as? NSNumber { return n.doubleValue }; return nil
}
func _shimEq(_ a: Any, _ b: Any) -> Bool {
    if let x = a as? Bool, let y = b as? Bool { return x == y }
    if let x = _num(a), let y = _num(b) { return x == y }
    if let x = a as? String, let y = b as? String { return x == y }
    return NSDictionary(dictionary: ["v": a]).isEqual(to: ["v": b])
}
SW
python3 - "$P" <<'PY'
import sys,pathlib
for f in pathlib.Path(sys.argv[1]).joinpath('Tests').rglob('*.swift'):
    t=f.read_text(); o=t
    t=t.replace('NSDictionary(dictionary: ["v": $0]).isEqual(to: ["v": value])','_shimEq($0, value)')
    if t!=o: f.write_text(t)
PY
}
apply_shims "$P"
cd "$P"
"$SWIFT" test 2>&1 | tee "$WORK/swift-test.log" | grep -E "error: |Executed .* tests" || true
echo "Full log: $WORK/swift-test.log"
