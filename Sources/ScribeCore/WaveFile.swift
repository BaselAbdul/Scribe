import Foundation

/// A sound as the simplest kind of file, in memory.
public enum WaveFile {
    public static func data(_ samples: [Float], rate: Int) -> Data {
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(Data("RIFF".utf8)); add(UInt32(36 + samples.count * 2)); data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8)); add(UInt32(samples.count * 2))
        for sample in samples { add(Int16((max(-1, min(1, sample)) * 32_767).rounded())) }
        return data
    }
}
