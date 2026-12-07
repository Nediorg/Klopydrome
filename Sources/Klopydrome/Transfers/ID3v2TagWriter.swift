import Foundation
import NavidromeClient

enum ID3v2TagWriter {
    static func write(_ metadata: AudioTagMetadata, toMP3At url: URL) throws {
        let existingOffset = try existingID3v2Size(at: url)
        let preservedAPIC: Data? = if metadata.coverArtData == nil || metadata.coverArtData?.isEmpty == true,
                                      existingOffset > 10 {
            extractExistingAPICFrame(at: url, tagSize: existingOffset)
        } else {
            nil
        }
        let tagData = buildID3v23Tag(from: metadata, preservedAPICFrame: preservedAPIC)

        try AudioMetadataWriter.rewriteAtomically(at: url, fileExtension: "mp3") { writer in
            try writer.write(contentsOf: tagData)
            try AudioMetadataWriter.copyRemainder(from: url, offset: UInt64(existingOffset), to: writer)
        }
    }

    private static func extractExistingAPICFrame(at url: URL, tagSize: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: tagSize), data.count >= 20 else { return nil }
        let version = data[3]
        guard version == 3 || version == 4 else { return nil }
        var offset = 10
        while offset + 10 <= data.count {
            let idBytes = data[offset..<(offset + 4)]
            if idBytes.allSatisfy({ $0 == 0 }) { break }
            let frameSize: Int
            if version == 4 {
                frameSize = (Int(data[offset + 4] & 0x7F) << 21)
                    | (Int(data[offset + 5] & 0x7F) << 14)
                    | (Int(data[offset + 6] & 0x7F) << 7)
                    | Int(data[offset + 7] & 0x7F)
            } else {
                frameSize = (Int(data[offset + 4]) << 24)
                    | (Int(data[offset + 5]) << 16)
                    | (Int(data[offset + 6]) << 8)
                    | Int(data[offset + 7])
            }
            guard frameSize > 0, offset + 10 + frameSize <= data.count else { break }
            if String(bytes: idBytes, encoding: .ascii) == "APIC" {
                let payload = data[(offset + 10)..<(offset + 10 + frameSize)]
                return frame("APIC", payload: Data(payload))
            }
            offset += 10 + frameSize
        }
        return nil
    }

    private static func existingID3v2Size(at url: URL) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let header = try handle.read(upToCount: 10) ?? Data()
        guard header.count == 10,
              header[0] == 0x49, header[1] == 0x44, header[2] == 0x33,
              (header[6] & 0x80) == 0,
              (header[7] & 0x80) == 0,
              (header[8] & 0x80) == 0,
              (header[9] & 0x80) == 0 else {
            return 0
        }
        let bodySize = (Int(header[6]) << 21)
            | (Int(header[7]) << 14)
            | (Int(header[8]) << 7)
            | Int(header[9])
        let hasFooter = header[3] == 0x04 && (header[5] & 0x10) != 0
        let total = 10 + bodySize + (hasFooter ? 10 : 0)
        guard UInt64(total) < fileSize else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return total
    }

    private static func buildID3v23Tag(from m: AudioTagMetadata, preservedAPICFrame: Data? = nil) -> Data {
        var frames = Data()
        let stringPairs: [(String, String?)] = [
            ("TIT2", m.title), ("TPE1", m.artist), ("TPE2", m.albumArtist),
            ("TALB", m.album), ("TCON", m.genre)
        ]
        for (id, value) in stringPairs {
            if let value, !value.isEmpty { frames.append(textFrame(id, value: value)) }
        }
        let intPairs: [(String, Int?)] = [
            ("TRCK", m.trackNumber), ("TPOS", m.discNumber), ("TYER", m.year), ("TBPM", m.bpm)
        ]
        for (id, value) in intPairs {
            if let value, value > 0 { frames.append(textFrame(id, value: "\(value)")) }
        }
        if let img = m.coverArtData, !img.isEmpty {
            frames.append(apicFrame(imageData: img, mimeType: m.coverArtMimeType ?? "image/jpeg"))
        } else if let preservedAPICFrame {
            frames.append(preservedAPICFrame)
        }

        var tag = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00])
        tag.append(synchsafeUInt32(UInt32(frames.count)))
        tag.append(frames)
        return tag
    }

    private static func textFrame(_ id: String, value: String) -> Data {
        var payload = Data([0x01, 0xFF, 0xFE])
        if let utf16 = value.data(using: .utf16LittleEndian) {
            payload.append(utf16)
        }
        return frame(id, payload: payload)
    }

    private static func apicFrame(imageData: Data, mimeType: String) -> Data {
        var payload = Data([0x00])
        payload.append(Data(mimeType.utf8))
        payload.append(0x00)
        payload.append(0x03)
        payload.append(0x00)
        payload.append(imageData)
        return frame("APIC", payload: payload)
    }

    private static func frame(_ id: String, payload: Data) -> Data {
        var out = Data(id.utf8.prefix(4))
        out.appendBigEndian(UInt32(payload.count))
        out.append(contentsOf: [0x00, 0x00])
        out.append(payload)
        return out
    }

    private static func synchsafeUInt32(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ])
    }
}
