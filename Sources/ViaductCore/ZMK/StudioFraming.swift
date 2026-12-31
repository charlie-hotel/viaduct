public enum StudioFraming {
    public static let startOfFrame: UInt8 = 0xAB
    public static let escape: UInt8 = 0xAC
    public static let endOfFrame: UInt8 = 0xAD

    public static func encode(_ payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [startOfFrame]
        out.reserveCapacity(payload.count + 2)
        for byte in payload {
            if byte == startOfFrame || byte == escape || byte == endOfFrame { out.append(escape) }
            out.append(byte)
        }
        out.append(endOfFrame)
        return out
    }

    public struct Decoder: Sendable {
        private enum State: Sendable { case idle, data, escaped }

        private var state = State.idle
        private var buffer: [UInt8] = []
        public private(set) var discarded = 0

        public init() {}

        public mutating func feed(_ bytes: [UInt8]) -> [[UInt8]] {
            var frames: [[UInt8]] = []
            for byte in bytes {
                switch state {
                case .idle:
                    if byte == StudioFraming.startOfFrame {
                        state = .data
                        buffer.removeAll(keepingCapacity: true)
                    } else {
                        discarded += 1
                    }
                case .data:
                    switch byte {
                    case StudioFraming.startOfFrame:
                        discarded += buffer.count
                        buffer.removeAll(keepingCapacity: true)
                    case StudioFraming.escape:
                        state = .escaped
                    case StudioFraming.endOfFrame:
                        frames.append(buffer)
                        buffer.removeAll(keepingCapacity: true)
                        state = .idle
                    default:
                        buffer.append(byte)
                    }
                case .escaped:
                    buffer.append(byte)
                    state = .data
                }
            }
            return frames
        }
    }
}
