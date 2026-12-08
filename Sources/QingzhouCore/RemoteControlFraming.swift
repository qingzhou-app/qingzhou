import Foundation

public enum RemoteControlFrameError: Error, Equatable, Sendable {
    case emptyPayload
    case frameTooLarge(Int)
}

/// 4 字节大端长度前缀流式分帧器：`[UInt32 BE length][payload]`，上限 `maxFrameBytes`（1 MiB）。
public enum RemoteControlFrameCodec {
    public static func encode(_ payload: Data) throws -> Data {
        guard !payload.isEmpty else {
            throw RemoteControlFrameError.emptyPayload
        }
        guard payload.count <= RemoteControlProtocolConstants.maxFrameBytes else {
            throw RemoteControlFrameError.frameTooLarge(payload.count)
        }
        var bigEndianLength = UInt32(payload.count).bigEndian
        var frame = Data(capacity: 4 + payload.count)
        withUnsafeBytes(of: &bigEndianLength) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    public struct Decoder: Sendable {
        private var buffer = Data()

        public init() {}

        public mutating func append(_ chunk: Data) throws -> [Data] {
            if !chunk.isEmpty {
                buffer.append(chunk)
            }
            var frames: [Data] = []
            var offset = 0
            let total = buffer.count
            let base = buffer.startIndex

            while total - offset >= 4 {
                let b0 = UInt32(buffer[base + offset])
                let b1 = UInt32(buffer[base + offset + 1])
                let b2 = UInt32(buffer[base + offset + 2])
                let b3 = UInt32(buffer[base + offset + 3])
                let rawLength = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3

                if rawLength == 0 {
                    buffer.removeAll()
                    throw RemoteControlFrameError.emptyPayload
                }
                if rawLength > UInt32(RemoteControlProtocolConstants.maxFrameBytes) {
                    buffer.removeAll()
                    throw RemoteControlFrameError.frameTooLarge(Int(truncatingIfNeeded: rawLength))
                }

                let length = Int(rawLength)
                guard total - offset >= 4 + length else {
                    break
                }

                let payloadStart = base + offset + 4
                let payloadEnd = payloadStart + length
                frames.append(Data(buffer[payloadStart..<payloadEnd]))
                offset += 4 + length
            }

            if offset > 0 {
                if offset == total {
                    buffer.removeAll(keepingCapacity: true)
                } else {
                    buffer = Data(buffer[(base + offset)...])
                }
            }
            return frames
        }
    }
}
