import Foundation
import NavidromeClient

enum FLACTagWriter {
    private static let maxMetadataBlockLength = 0xFF_FFFF

    static func write(_ metadata: AudioTagMetadata, toFLACAt url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        guard let magic = try handle.read(upToCount: 4),
              magic == Data([0x66, 0x4C, 0x61, 0x43]) else {
            return
        }

        var audioStartOffset: UInt64 = 4
        var streamInfoBlock: Data?
        var existingVorbisBlock: Data?
        var preservedBlocks: [(type: UInt8, data: Data)] = []
        let keepExistingPicture = metadata.coverArtData == nil || metadata.coverArtData?.isEmpty == true
        var sawLastBlock = false

        while true {
            guard let header = try handle.read(upToCount: 4), header.count == 4 else { return }
            let isLast = (header[0] & 0x80) != 0
            let type = header[0] & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])

            let blockData: Data
            if length == 0 {
                blockData = Data()
            } else {
                guard let readData = try handle.read(upToCount: length), readData.count == length else { return }
                blockData = readData
            }

            if type == 0 && streamInfoBlock == nil {
                streamInfoBlock = blockData
            } else if type == 4 && existingVorbisBlock == nil {
                existingVorbisBlock = blockData
            } else if type == 2 || type == 3 || type == 5 || (type == 6 && keepExistingPicture) {
                preservedBlocks.append((type: type, data: blockData))
            }
            audioStartOffset += UInt64(4 + length)
            if isLast {
                sawLastBlock = true
                break
            }
        }

        guard sawLastBlock, let streamInfo = streamInfoBlock, streamInfo.count == 34 else { return }
        let parsed = ParsedFLAC(
            streamInfo: streamInfo,
            existingVorbis: existingVorbisBlock,
            preservedBlocks: preservedBlocks,
            audioStartOffset: audioStartOffset
        )
        try writeNewFLAC(metadata: metadata, parsed: parsed, sourceURL: url)
    }

    private struct ParsedFLAC {
        let streamInfo: Data
        let existingVorbis: Data?
        let preservedBlocks: [(type: UInt8, data: Data)]
        let audioStartOffset: UInt64
    }

    private static func writeNewFLAC(
        metadata: AudioTagMetadata,
        parsed: ParsedFLAC,
        sourceURL: URL
    ) throws {
        let vorbisComment = buildVorbisComment(from: metadata, preserving: parsed.existingVorbis)
        guard vorbisComment.count <= maxMetadataBlockLength else {
            throw CocoaError(.fileWriteUnknown)
        }
        let rawPictureBlock = metadata.coverArtData.flatMap { data -> Data? in
            guard !data.isEmpty else { return nil }
            return buildPictureBlock(imageData: data, mimeType: metadata.coverArtMimeType ?? "image/jpeg")
        }
        let pictureBlock = rawPictureBlock.flatMap { $0.count <= maxMetadataBlockLength ? $0 : nil }

        var trailingBlocks: [(type: UInt8, data: Data)] = parsed.preservedBlocks
        trailingBlocks.append((type: 4, data: vorbisComment))
        if let pictureBlock {
            trailingBlocks.append((type: 6, data: pictureBlock))
        }

        try AudioMetadataWriter.rewriteAtomically(at: sourceURL, fileExtension: "flac") { writer in
            try writer.write(contentsOf: Data([0x66, 0x4C, 0x61, 0x43]))
            try writeBlock(writer: writer, type: 0, isLast: trailingBlocks.isEmpty, data: parsed.streamInfo)
            for (index, block) in trailingBlocks.enumerated() {
                try writeBlock(
                    writer: writer,
                    type: block.type,
                    isLast: index == trailingBlocks.count - 1,
                    data: block.data
                )
            }
            try AudioMetadataWriter.copyRemainder(from: sourceURL, offset: parsed.audioStartOffset, to: writer)
        }
    }

    private static func writeBlock(writer: FileHandle, type: UInt8, isLast: Bool, data: Data) throws {
        guard data.count <= maxMetadataBlockLength else {
            throw CocoaError(.fileWriteUnknown)
        }
        var header = [UInt8](repeating: 0, count: 4)
        header[0] = (isLast ? 0x80 : 0x00) | (type & 0x7F)
        let len = data.count
        header[1] = UInt8((len >> 16) & 0xFF)
        header[2] = UInt8((len >> 8) & 0xFF)
        header[3] = UInt8(len & 0xFF)
        try writer.write(contentsOf: Data(header))
        try writer.write(contentsOf: data)
    }

    private static let managedVorbisKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUMARTIST", "ALBUM", "GENRE",
        "TRACKNUMBER", "DISCNUMBER", "DATE", "BPM"
    ]

    private static func buildVorbisComment(from m: AudioTagMetadata, preserving existing: Data?) -> Data {
        var entries = managedVorbisEntries(from: m)
        if let existing {
            for entry in parseVorbisComments(existing) {
                guard let eq = entry.firstIndex(of: "=") else { continue }
                let key = entry[..<eq].uppercased()
                if !managedVorbisKeys.contains(key) {
                    entries.append(entry)
                }
            }
        }

        var out = Data()
        let vendor = "Klopydrome"
        out.appendLittleEndian(UInt32(vendor.utf8.count))
        out.append(Data(vendor.utf8))

        out.appendLittleEndian(UInt32(entries.count))
        for entry in entries {
            let entryBytes = Data(entry.utf8)
            out.appendLittleEndian(UInt32(entryBytes.count))
            out.append(entryBytes)
        }
        return out
    }

    private static func managedVorbisEntries(from m: AudioTagMetadata) -> [String] {
        var entries: [String] = []
        let stringPairs: [(String, String?)] = [
            ("TITLE", m.title), ("ARTIST", m.artist), ("ALBUMARTIST", m.albumArtist),
            ("ALBUM", m.album), ("GENRE", m.genre)
        ]
        for (key, value) in stringPairs {
            if let value, !value.isEmpty { entries.append("\(key)=\(value)") }
        }
        let intPairs: [(String, Int?)] = [
            ("TRACKNUMBER", m.trackNumber), ("DISCNUMBER", m.discNumber), ("DATE", m.year), ("BPM", m.bpm)
        ]
        for (key, value) in intPairs {
            if let value, value > 0 { entries.append("\(key)=\(value)") }
        }
        return entries
    }

    private static func parseVorbisComments(_ data: Data) -> [String] {
        var offset = 0
        guard let vendorLen = readLittleEndianUInt32(data, at: offset) else { return [] }
        offset += 4 + Int(vendorLen)
        guard offset <= data.count, let count = readLittleEndianUInt32(data, at: offset) else { return [] }
        offset += 4
        var result: [String] = []
        for _ in 0..<min(Int(count), 512) {
            guard let len = readLittleEndianUInt32(data, at: offset) else { break }
            offset += 4
            let end = offset + Int(len)
            guard end <= data.count else { break }
            if let str = String(data: data[offset..<end], encoding: .utf8) {
                result.append(str)
            }
            offset = end
        }
        return result
    }

    private static func readLittleEndianUInt32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func buildPictureBlock(imageData: Data, mimeType: String) -> Data {
        var out = Data()
        out.appendBigEndian(UInt32(3))

        let mimeBytes = Data(mimeType.utf8)
        out.appendBigEndian(UInt32(mimeBytes.count))
        out.append(mimeBytes)

        out.appendBigEndian(UInt32(0))
        out.append(contentsOf: [UInt8](repeating: 0, count: 16))
        out.appendBigEndian(UInt32(imageData.count))
        out.append(imageData)
        return out
    }
}
