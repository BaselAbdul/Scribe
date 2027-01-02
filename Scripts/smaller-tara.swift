// smaller-tara <ggml-tara-q8_0.bin> <ggml-tara-q5_0.bin>
//
// The ear for two languages for Macs with up to 16 GB of memory, made from the larger one: the
// weights go from 8 bits to 5. It is what whisper.cpp's own quantize does, which cannot start from
// a file that is already small. The loss of the first step is so slight that the two steps
// together hear as well as one. Measured with Scripts/measure.sh.
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else { print("usage: smaller-tara <in> <out>"); exit(2) }
let data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .mappedIfSafe)
var at = 0
func number() -> Int32 { defer { at += 4 }; return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int32.self) } }
var out = Data(capacity: data.count)
func put(_ value: Int32) { withUnsafeBytes(of: value) { out.append(contentsOf: $0) } }
func copy(_ count: Int) { out.append(data[at..<at + count]); at += count }

put(number())                              // magic
for _ in 0..<10 { put(number()) }          // sizes
let kind = number(); precondition(kind % 1000 == 7, "this is not an 8-bit model")
put(kind - 7 + 8)                          // mostly q8_0 -> mostly q5_0
let mels = number(), bins = number(); put(mels); put(bins); copy(Int(mels * bins) * 4)
let words = number(); put(words)
for _ in 0..<words { let length = number(); put(length); copy(Int(length)) }

var changed = 0, kept = 0
while at < data.count {
    let dimensions = number(), name = number(), type = number()
    put(dimensions); put(name); put(type == 8 ? 6 : type)
    var count = 1
    for _ in 0..<dimensions { let n = number(); put(n); count *= Int(n) }
    copy(Int(name))
    guard type == 8 else { copy(count * (type == 0 ? 4 : 2)); precondition(type == 0 || type == 1, "unknown kind of weights \(type)"); kept += 1; continue }
    let blocks = count / 32
    var row = [UInt8](repeating: 0, count: blocks * 22)
    let start = at
    data.withUnsafeBytes { raw in
        row.withUnsafeMutableBytes { to in
            nonisolated(unsafe) let raw = raw, to = to
            DispatchQueue.concurrentPerform(iterations: (blocks + 4095) / 4096) { part in
                var x = [Float](repeating: 0, count: 32)
                for block in part * 4096..<min(blocks, (part + 1) * 4096) {
                    let from = start + block * 34, scale = Float(Float16(bitPattern: raw.loadUnaligned(fromByteOffset: from, as: UInt16.self)))
                    var most: Float = 0, peak: Float = 0
                    for i in 0..<32 { x[i] = Float(raw.load(fromByteOffset: from + 2 + i, as: Int8.self)) * scale; if abs(x[i]) > most { most = abs(x[i]); peak = x[i] } }
                    let step = peak / -16, inverse = step != 0 ? 1 / step : 0, into = block * 22
                    to.storeBytes(of: Float16(step).bitPattern, toByteOffset: into, as: UInt16.self)
                    var high: UInt32 = 0
                    for i in 0..<16 {
                        let a = UInt8(min(31, Int8(x[i] * inverse + 16.5))), b = UInt8(min(31, Int8(x[i + 16] * inverse + 16.5)))
                        to[into + 6 + i] = (a & 0x0F) | ((b & 0x0F) << 4)
                        high |= UInt32((a & 0x10) >> 4) << UInt32(i)
                        high |= UInt32((b & 0x10) >> 4) << UInt32(i + 16)
                    }
                    to.storeBytes(of: high, toByteOffset: into + 2, as: UInt32.self)
                }
            }
        }
    }
    out.append(contentsOf: row); at += blocks * 34; changed += 1
}
try out.write(to: URL(fileURLWithPath: arguments[2]))
print("\(changed) tables made smaller, \(kept) kept, \(out.count) bytes")
