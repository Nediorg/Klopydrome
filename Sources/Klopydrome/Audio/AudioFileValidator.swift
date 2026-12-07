import Foundation
import Darwin

enum AudioFileValidator {
    private struct HeaderProbe {
        let isUncompressedPCM: Bool
        let bodyStart: Int64
    }

    static func isValidAudioFile(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size >= 4096 else {
            return false
        }

        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        guard let probe = probeHeader(fd: fd, size: size) else { return false }
        return validateFileIntegrity(
            fd: fd,
            size: size,
            bodyStart: probe.bodyStart,
            skipZeroSliceCheck: probe.isUncompressedPCM
        )
    }

    private static func validateFileIntegrity(
        fd: Int32,
        size: Int64,
        bodyStart: Int64,
        skipZeroSliceCheck: Bool
    ) -> Bool {
        let holeOffset = lseek(fd, 0, SEEK_HOLE)
        if holeOffset >= 0 && holeOffset < size {
            return false
        }

        let bodySize = size - bodyStart
        guard !skipZeroSliceCheck, bodySize > 65536 else { return true }
        let step = bodySize / 8
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { sample in
            guard let baseAddress = sample.baseAddress else { return false }
            for stepIndex: Int64 in 1...7 {
                let offset = bodyStart + stepIndex * step
                guard offset + 512 <= size else { continue }
                let readCount = pread(fd, baseAddress, 512, off_t(offset))
                if readCount == 512 && sample.allSatisfy({ $0 == 0 }) {
                    return false
                }
            }
            return true
        }
    }

    private static func probeHeader(fd: Int32, size: Int64) -> HeaderProbe? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { header in
            guard let baseAddress = header.baseAddress else { return nil }
            let bytesRead = pread(fd, baseAddress, 64, 0)
            guard bytesRead >= 12 else { return nil }
            let slice = UnsafeBufferPointer(rebasing: header.prefix(bytesRead))
            guard !slice.allSatisfy({ $0 == 0 }) else { return nil }

            if let first = slice.first(where: {
                $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D
            }), first == 0x3C || first == 0x7B || first == 0x5B {
                return nil
            }

            guard matchAudioHeader(slice) else { return nil }
            return HeaderProbe(
                isUncompressedPCM: isUncompressedPCMHeader(slice),
                bodyStart: audioBodyStartOffset(fd: fd, size: size, header: slice)
            )
        }
    }

    private static func audioBodyStartOffset(fd: Int32, size: Int64, header: UnsafeBufferPointer<UInt8>) -> Int64 {
        if header.count >= 4,
           header[0] == 0x66, header[1] == 0x4C, header[2] == 0x61, header[3] == 0x43 {
            return flacAudioStartOffset(fd: fd, size: size)
        }
        if header.count >= 10,
           header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 {
            let tagSize = (Int64(header[6] & 0x7F) << 21)
                | (Int64(header[7] & 0x7F) << 14)
                | (Int64(header[8] & 0x7F) << 7)
                | Int64(header[9] & 0x7F)
            let footerSize: Int64 = (header[5] & 0x10) != 0 ? 10 : 0
            return min(size, 10 + tagSize + footerSize)
        }
        return 0
    }

    private static func flacAudioStartOffset(fd: Int32, size: Int64) -> Int64 {
        var offset: Int64 = 4
        var blockHeader: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
        for _ in 0..<64 {
            guard offset + 4 <= size else { return 0 }
            let readCount = withUnsafeMutableBytes(of: &blockHeader) { raw in
                pread(fd, raw.baseAddress, 4, off_t(offset))
            }
            guard readCount == 4 else { return 0 }
            let isLast = (blockHeader.0 & 0x80) != 0
            let length = (Int64(blockHeader.1) << 16)
                | (Int64(blockHeader.2) << 8)
                | Int64(blockHeader.3)
            offset += 4 + length
            if offset > size { return 0 }
            if isLast { return offset }
        }
        return 0
    }

    private static func isUncompressedPCMHeader(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        if b.count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
            && b[8] == 0x57 && b[9] == 0x41 && b[10] == 0x56 && b[11] == 0x45 { return true }
        if b.count >= 12 && b[0] == 0x46 && b[1] == 0x4F && b[2] == 0x52 && b[3] == 0x4D
            && b[8] == 0x41 && b[9] == 0x49 && b[10] == 0x46 && (b[11] == 0x46 || b[11] == 0x43) { return true }
        if b.count >= 4 && b[0] == 0x63 && b[1] == 0x61 && b[2] == 0x66 && b[3] == 0x66 { return true }
        return false
    }

    private static func matchAudioHeader(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        matchStandardAudioHeader(b) || matchExtendedAudioHeader(b) || matchAdditionalAudioHeader(b)
    }

    private static func matchStandardAudioHeader(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        if b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 { return true }
        if b[0] == 0xFF && (b[1] & 0xE0) == 0xE0 { return true }
        if b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53 { return true }
        if b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43 { return true }
        if b.count >= 8 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 { return true }
        if b.count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
            && b[8] == 0x57 && b[9] == 0x41 && b[10] == 0x56 && b[11] == 0x45 { return true }
        return false
    }

    private static func matchExtendedAudioHeader(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        if b.count >= 12 && b[0] == 0x46 && b[1] == 0x4F && b[2] == 0x52 && b[3] == 0x4D
            && b[8] == 0x41 && b[9] == 0x49 && b[10] == 0x46 && (b[11] == 0x46 || b[11] == 0x43) { return true }
        if b.count >= 4 && b[0] == 0x4D && b[1] == 0x41 && b[2] == 0x43 && b[3] == 0x20 { return true }
        if b.count >= 4 && b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 { return true }
        if b.count >= 4 && b[0] == 0x63 && b[1] == 0x61 && b[2] == 0x66 && b[3] == 0x66 { return true }
        if b.count >= 4 && b[0] == 0x77 && b[1] == 0x76 && b[2] == 0x70 && b[3] == 0x6B { return true }
        if b.count >= 4 && b[0] == 0x54 && b[1] == 0x54 && b[2] == 0x41 && (b[3] == 0x31 || b[3] == 0x32) { return true }
        return false
    }

    private static func matchAdditionalAudioHeader(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        if b.count >= 4 && b[0] == 0x44 && b[1] == 0x53 && b[2] == 0x44 && b[3] == 0x20 { return true }
        if b.count >= 4 && b[0] == 0x46 && b[1] == 0x52 && b[2] == 0x4D && b[3] == 0x38 { return true }
        if b.count >= 5 && b[0] == 0x23 && b[1] == 0x21 && b[2] == 0x41 && b[3] == 0x4D && b[4] == 0x52 { return true }
        if b.count >= 8 && b[0] == 0x30 && b[1] == 0x26 && b[2] == 0xB2 && b[3] == 0x75
            && b[4] == 0x8E && b[5] == 0x66 && b[6] == 0xCF && b[7] == 0x11 { return true }
        if b.count >= 4 && b[0] == 0x4D && b[1] == 0x50 && b[2] == 0x43 && b[3] == 0x4B { return true }
        if b.count >= 3 && b[0] == 0x4D && b[1] == 0x50 && b[2] == 0x2B { return true }
        return false
    }
}
