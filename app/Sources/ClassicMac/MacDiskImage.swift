import Foundation

// Minimal, read-only inspection of the on-disk metadata that classic Mac OS
// uses to identify a startup volume. This deliberately does not mount the
// image: it can safely inspect a just-stopped VM without Disk Arbitration UI
// or changing any HFS/HFS+ state.
enum MacDiskImage {
    private static let driverDescriptorSignature: UInt16 = 0x4552 // "ER"
    private static let partitionMapSignature: UInt16 = 0x504D // "PM"
    private static let hfsSignature: UInt16 = 0x4244 // "BD"
    private static let hfsPlusSignature: UInt16 = 0x482B // "H+"
    private static let hfsXSignature: UInt16 = 0x4858 // "HX"

    static func hasBlessedSystemFolder(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let attributes = try? FileManager.default.attributesOfItem(
                atPath: url.path
              ),
              let fileSize = (attributes[.size] as? NSNumber)?.uint64Value,
              fileSize >= 1_536 else {
            return false
        }
        defer { try? handle.close() }

        guard let blockZero = read(
            handle,
            at: 0,
            count: 512,
            fileSize: fileSize
        ) else {
            return false
        }

        var blockSize: UInt64 = 512
        if uint16(blockZero, at: 0) == driverDescriptorSignature,
           let declared = uint16(blockZero, at: 2) {
            let candidate = UInt64(declared)
            if candidate >= 512,
               candidate <= 4_096,
               candidate.isPowerOfTwo {
                blockSize = candidate
            }
        }

        // Apple-partitioned disks describe their HFS volumes in one or more
        // 512-byte (or driver-declared) partition-map entries. A bare volume
        // remains useful for tests and imported images, so fall back to offset
        // zero when no partition map is present.
        guard let firstEntry = read(
            handle,
            at: blockSize,
            count: Int(blockSize),
            fileSize: fileSize
        ), uint16(firstEntry, at: 0) == partitionMapSignature else {
            return isBlessedVolume(
                handle,
                startingAt: 0,
                byteCount: fileSize,
                fileSize: fileSize
            )
        }

        guard let declaredEntries = uint32(firstEntry, at: 4),
              declaredEntries > 0 else {
            return false
        }
        // Real maps are tiny. The bound prevents a damaged image from turning
        // a metadata check into millions of reads.
        let entryCount = min(Int(declaredEntries), 4_096)
        for index in 1...entryCount {
            let (entryOffset, offsetOverflow) = blockSize.multipliedReportingOverflow(
                by: UInt64(index)
            )
            if offsetOverflow { return false }
            guard let entry = read(
                handle,
                at: entryOffset,
                count: Int(blockSize),
                fileSize: fileSize
            ), uint16(entry, at: 0) == partitionMapSignature else {
                continue
            }
            guard let type = asciiString(entry, range: 48..<80),
                  type == "Apple_HFS" || type == "Apple_HFSX",
                  let startBlock = uint32(entry, at: 8),
                  let blockCount = uint32(entry, at: 12) else {
                continue
            }
            let (start, startOverflow) = blockSize.multipliedReportingOverflow(
                by: UInt64(startBlock)
            )
            let (length, lengthOverflow) = blockSize.multipliedReportingOverflow(
                by: UInt64(blockCount)
            )
            guard !startOverflow, !lengthOverflow,
                  start < fileSize, length >= 1_536 else {
                continue
            }
            if isBlessedVolume(
                handle,
                startingAt: start,
                byteCount: length,
                fileSize: fileSize
            ) {
                return true
            }
        }
        return false
    }

    private static func isBlessedVolume(
        _ handle: FileHandle,
        startingAt volumeStart: UInt64,
        byteCount: UInt64,
        fileSize: UInt64
    ) -> Bool {
        guard let headerOffset = adding(volumeStart, 1_024),
              let header = read(
                handle,
                at: headerOffset,
                count: 512,
                fileSize: fileSize
              ), let signature = uint16(header, at: 0) else {
            return false
        }

        if signature == hfsPlusSignature || signature == hfsXSignature {
            return hfsPlusVolumeIsBlessed(header)
        }
        guard signature == hfsSignature else { return false }

        // Mac OS normally initializes HFS+ inside an HFS wrapper. The wrapper
        // itself is blessed even on an otherwise blank HFS+ disk, so only the
        // embedded volume's Finder metadata proves the installed system is
        // bootable.
        if let embeddedSignature = uint16(header, at: 124),
           embeddedSignature == hfsPlusSignature ||
            embeddedSignature == hfsXSignature {
            guard let allocationBlockSize = uint32(header, at: 20),
                  allocationBlockSize >= 512,
                  UInt64(allocationBlockSize).isPowerOfTwo,
                  let allocationStart = uint16(header, at: 28),
                  let embeddedStartBlock = uint16(header, at: 126),
                  let embeddedBlockCount = uint16(header, at: 128),
                  embeddedBlockCount > 0 else {
                return false
            }

            let allocationBase = UInt64(allocationStart) * 512
            let embeddedWithinWrapper = UInt64(embeddedStartBlock) *
                UInt64(allocationBlockSize)
            guard let relativeStart = adding(
                allocationBase,
                embeddedWithinWrapper
            ), let embeddedStart = adding(volumeStart, relativeStart) else {
                return false
            }
            let embeddedLength = UInt64(embeddedBlockCount) *
                UInt64(allocationBlockSize)
            guard let embeddedEnd = adding(relativeStart, embeddedLength),
                  embeddedEnd <= byteCount,
                  let embeddedHeaderOffset = adding(embeddedStart, 1_024),
                  let embeddedHeader = read(
                    handle,
                    at: embeddedHeaderOffset,
                    count: 512,
                    fileSize: fileSize
                  ), let actualSignature = uint16(embeddedHeader, at: 0),
                  actualSignature == hfsPlusSignature ||
                    actualSignature == hfsXSignature else {
                return false
            }
            return hfsPlusVolumeIsBlessed(embeddedHeader)
        }

        // On HFS, the first Finder-info word is the blessed System Folder's
        // catalog node ID. Zero explicitly means there is no startup system.
        return uint32(header, at: 92).map { $0 != 0 } ?? false
    }

    private static func hfsPlusVolumeIsBlessed(_ header: Data) -> Bool {
        // HFS Plus finderInfo[0] has the same meaning as the HFS field: the
        // directory ID containing the bootable system, or zero if none.
        uint32(header, at: 80).map { $0 != 0 } ?? false
    }

    private static func read(
        _ handle: FileHandle,
        at offset: UInt64,
        count: Int,
        fileSize: UInt64
    ) -> Data? {
        guard count > 0,
              let end = adding(offset, UInt64(count)),
              end <= fileSize else {
            return nil
        }
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count),
                  data.count == count else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func uint16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[data.startIndex + offset]) << 8 |
            UInt16(data[data.startIndex + offset + 1])
    }

    private static func uint32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[data.startIndex + offset]) << 24 |
            UInt32(data[data.startIndex + offset + 1]) << 16 |
            UInt32(data[data.startIndex + offset + 2]) << 8 |
            UInt32(data[data.startIndex + offset + 3])
    }

    private static func asciiString(
        _ data: Data,
        range: Range<Int>
    ) -> String? {
        guard range.lowerBound >= 0, range.upperBound <= data.count else {
            return nil
        }
        let bytes = data[range]
        let terminator = bytes.firstIndex(of: 0) ?? bytes.endIndex
        return String(data: bytes[..<terminator], encoding: .ascii)
    }

    private static func adding(_ lhs: UInt64, _ rhs: UInt64) -> UInt64? {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : value
    }

    // MARK: - Installer CD / ISO Auto-Detection & Intel mach_kernel Rejection

    struct MachOArchitectures: Equatable, Sendable {
        var hasPowerPC: Bool = false
        var hasPowerPC64: Bool = false
        var hasX86: Bool = false
        var hasX86_64: Bool = false
        var hasARM64: Bool = false

        var supportsPowerPC: Bool { hasPowerPC || hasPowerPC64 }
        var supportsIntel: Bool { hasX86 || hasX86_64 }
        var isIntelOnly: Bool { supportsIntel && !supportsPowerPC }
        var isEmpty: Bool { !supportsPowerPC && !supportsIntel && !hasARM64 }
    }

    struct InstallerImageInspection: Equatable, Sendable {
        let volumeName: String?
        let machOArchitectures: MachOArchitectures?
        let isIntelOnlyMacOSX: Bool
        let suggestedFamily: MachineFamily?
        let suggestedName: String?
        let summary: String?
        let rejectionReason: String?
    }

    static let cpuTypeX86: UInt32 = 0x0000_0007
    static let cpuTypeX86_64: UInt32 = 0x0100_0007
    static let cpuTypePowerPC: UInt32 = 0x0000_0012
    static let cpuTypePowerPC64: UInt32 = 0x0100_0012
    static let cpuTypeARM64: UInt32 = 0x0100_000C

    /// Inspects a Mach-O thin or Universal (Fat) binary header and returns the
    /// CPU architectures present.
    static func inspectMachOArchitectures(_ data: Data) -> MachOArchitectures? {
        guard let magic = uint32(data, at: 0) else { return nil }
        var archs = MachOArchitectures()

        func record(_ cpuType: UInt32) {
            switch cpuType {
            case cpuTypePowerPC: archs.hasPowerPC = true
            case cpuTypePowerPC64: archs.hasPowerPC64 = true
            case cpuTypeX86: archs.hasX86 = true
            case cpuTypeX86_64: archs.hasX86_64 = true
            case cpuTypeARM64: archs.hasARM64 = true
            default: break
            }
        }

        switch magic {
        case 0xCAFE_BABE: // FAT_MAGIC (big-endian)
            guard let rawCount = uint32(data, at: 4), rawCount > 0 else { return nil }
            let count = min(Int(rawCount), 32)
            for idx in 0..<count {
                let offset = 8 + idx * 20
                guard let cpu = uint32(data, at: offset) else { break }
                record(cpu)
            }
        case 0xCAFE_BABF: // FAT_MAGIC_64 (big-endian)
            guard let rawCount = uint32(data, at: 4), rawCount > 0 else { return nil }
            let count = min(Int(rawCount), 32)
            for idx in 0..<count {
                let offset = 8 + idx * 32
                guard let cpu = uint32(data, at: offset) else { break }
                record(cpu)
            }
        case 0xFEED_FACE, 0xFEED_FACF: // MH_MAGIC / MH_MAGIC_64 (big-endian)
            guard let cpu = uint32(data, at: 4) else { return nil }
            record(cpu)
        case 0xCEFA_EDFE, 0xCFFA_EDFE: // MH_CIGAM / MH_CIGAM_64 (little-endian)
            guard let cpu = uint32LE(data, at: 4) else { return nil }
            record(cpu)
        default:
            return nil
        }

        return archs.isEmpty ? nil : archs
    }

    /// Read-only inspection of a disc image (`.iso`, `.cdr`, `.toast`, `.img`, `.dmg`)
    /// to auto-suggest a ClassicMac machine family/name and reject Intel-only Mac OS X
    /// installer media lacking PowerPC `mach_kernel` slices.
    static func inspectInstallerImage(at url: URL) -> InstallerImageInspection {
        let filename = url.deletingPathExtension().lastPathComponent
        var volumeName: String?
        var machOArchs: MachOArchitectures?
        var rootEntries = Set<String>()

        if let handle = try? FileHandle(forReadingFrom: url),
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let fileSize = (attrs[.size] as? NSNumber)?.uint64Value,
           fileSize >= 2048 {
            defer { try? handle.close() }

            // 1. Inspect Apple Partition Map / HFS / HFS+ volumes (most Apple discs).
            let hfsInfo = inspectHFSVolumes(handle: handle, fileSize: fileSize)
            if let v = hfsInfo.volumeName, !v.isEmpty {
                volumeName = v
            }
            if let a = hfsInfo.machO {
                machOArchs = a
            }
            rootEntries.formUnion(hfsInfo.rootNames)

            // 2. Inspect ISO9660 Primary Volume Descriptor (sector 16) as well / fallback.
            let isoInfo = inspectISO9660(handle: handle, fileSize: fileSize)
            if volumeName == nil, let v = isoInfo.volumeName, !v.isEmpty {
                volumeName = v
            }
            if machOArchs == nil, let a = isoInfo.machO {
                machOArchs = a
            }
            rootEntries.formUnion(isoInfo.rootNames)
        }

        let lowerCombined = [volumeName ?? "", filename].joined(separator: " ").lowercased()

        // Explicit Intel-only detection via mach_kernel Mach-O CPU slices first.
        if let archs = machOArchs, archs.isIntelOnly {
            let reason = "This disc contains an Intel-only Mac OS X kernel (x86/x86_64 without PowerPC support). ClassicMac emulates 68k and PowerPC Macs and requires a PowerPC or Universal Mac OS X installer."
            return InstallerImageInspection(
                volumeName: volumeName,
                machOArchitectures: archs,
                isIntelOnlyMacOSX: true,
                suggestedFamily: nil,
                suggestedName: nil,
                summary: nil,
                rejectionReason: reason
            )
        }

        // Secondary filename/volume check for post-Leopard Intel-only releases (10.6+).
        if isKnownIntelOnlyOSXLabel(lowerCombined) {
            let reason = "This appears to be an Intel-only Mac OS X installer (10.6 Snow Leopard or newer). ClassicMac supports PowerPC Mac OS X 10.0 through 10.5.8."
            return InstallerImageInspection(
                volumeName: volumeName,
                machOArchitectures: machOArchs,
                isIntelOnlyMacOSX: true,
                suggestedFamily: nil,
                suggestedName: nil,
                summary: nil,
                rejectionReason: reason
            )
        }

        let hasMachKernel = machOArchs != nil || rootEntries.contains("mach_kernel")
        let hasOSXSystemDir = rootEntries.contains("system") && !rootEntries.contains("system folder")
        let hasClassicSystemFolder = rootEntries.contains("system folder")
        let hasMacOSROM = rootEntries.contains("mac os rom")

        let (family, name, desc) = classifyInstaller(
            lowerLabel: lowerCombined,
            volumeName: volumeName,
            hasMachKernel: hasMachKernel,
            hasOSXSystemDir: hasOSXSystemDir,
            hasClassicSystemFolder: hasClassicSystemFolder,
            hasMacOSROM: hasMacOSROM,
            machO: machOArchs
        )

        return InstallerImageInspection(
            volumeName: volumeName,
            machOArchitectures: machOArchs,
            isIntelOnlyMacOSX: false,
            suggestedFamily: family,
            suggestedName: name,
            summary: desc,
            rejectionReason: nil
        )
    }

    private struct VolumeProbeResult {
        var volumeName: String?
        var machO: MachOArchitectures?
        var rootNames: Set<String> = []
    }

    private static func inspectISO9660(handle: FileHandle, fileSize: UInt64) -> VolumeProbeResult {
        var res = VolumeProbeResult()
        guard let pvd = read(handle, at: 16 * 2048, count: 2048, fileSize: fileSize),
              pvd[pvd.startIndex] == 0x01,
              asciiString(pvd, range: 1..<6) == "CD001" else {
            return res
        }
        if let rawVol = asciiString(pvd, range: 40..<72) {
            let trimmed = rawVol.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                res.volumeName = trimmed
            }
        }
        // Root directory record sits at PVD offset 156.
        guard let rootLBA = uint32LE(pvd, at: 156 + 2),
              let rootLen = uint32LE(pvd, at: 156 + 10),
              rootLen > 0 else {
            return res
        }
        let readLen = min(Int(rootLen), 65_536)
        guard let dirOffset = adding(UInt64(rootLBA) * 2048, 0),
              let dirData = read(handle, at: dirOffset, count: readLen, fileSize: fileSize) else {
            return res
        }
        var pos = 0
        var scanned = 0
        while pos < dirData.count && scanned < 512 {
            let recLen = Int(dirData[dirData.startIndex + pos])
            if recLen == 0 {
                // Skip to next 2048-byte ISO sector boundary.
                let nextSector = ((pos / 2048) + 1) * 2048
                if nextSector <= pos { break }
                pos = nextSector
                continue
            }
            guard pos + recLen <= dirData.count, recLen >= 34 else { break }
            let nameLen = Int(dirData[dirData.startIndex + pos + 32])
            if nameLen > 0, pos + 33 + nameLen <= pos + recLen {
                let nameBytes = dirData[(dirData.startIndex + pos + 33)..<(dirData.startIndex + pos + 33 + nameLen)]
                if var entryName = String(data: nameBytes, encoding: .isoLatin1) {
                    if let semi = entryName.firstIndex(of: ";") {
                        entryName = String(entryName[..<semi])
                    }
                    let lower = entryName.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    if !lower.isEmpty {
                        res.rootNames.insert(lower)
                    }
                    if lower == "mach_kernel",
                       let extentLBA = uint32LE(dirData, at: pos + 2),
                       let dataLen = uint32LE(dirData, at: pos + 10),
                       dataLen >= 28 {
                        let sampleLen = min(Int(dataLen), 4096)
                        if let sample = read(handle, at: UInt64(extentLBA) * 2048, count: sampleLen, fileSize: fileSize) {
                            res.machO = inspectMachOArchitectures(sample)
                        }
                    }
                }
            }
            pos += recLen
            scanned += 1
        }
        return res
    }

    private static func inspectHFSVolumes(handle: FileHandle, fileSize: UInt64) -> VolumeProbeResult {
        var combined = VolumeProbeResult()
        guard let blockZero = read(handle, at: 0, count: 512, fileSize: fileSize) else {
            return combined
        }

        var blockSize: UInt64 = 512
        if uint16(blockZero, at: 0) == driverDescriptorSignature,
           let declared = uint16(blockZero, at: 2) {
            let candidate = UInt64(declared)
            if candidate >= 512, candidate <= 4_096, candidate.isPowerOfTwo {
                blockSize = candidate
            }
        }

        // Collect candidate (volumeStart, volumeLength) slices from APM or bare image.
        var slices: [(UInt64, UInt64)] = []
        if let firstEntry = read(handle, at: blockSize, count: Int(blockSize), fileSize: fileSize),
           uint16(firstEntry, at: 0) == partitionMapSignature,
           let declaredEntries = uint32(firstEntry, at: 4),
           declaredEntries > 0 {
            let entryCount = min(Int(declaredEntries), 256)
            for index in 1...entryCount {
                let (entryOffset, overflow) = blockSize.multipliedReportingOverflow(by: UInt64(index))
                if overflow { break }
                guard let entry = read(handle, at: entryOffset, count: Int(blockSize), fileSize: fileSize),
                      uint16(entry, at: 0) == partitionMapSignature,
                      let type = asciiString(entry, range: 48..<80),
                      type == "Apple_HFS" || type == "Apple_HFSX",
                      let startBlock = uint32(entry, at: 8),
                      let blockCount = uint32(entry, at: 12) else {
                    continue
                }
                let (start, sOv) = blockSize.multipliedReportingOverflow(by: UInt64(startBlock))
                let (length, lOv) = blockSize.multipliedReportingOverflow(by: UInt64(blockCount))
                if !sOv, !lOv, start < fileSize, length >= 1_536 {
                    slices.append((start, length))
                }
            }
        } else {
            slices.append((0, fileSize))
        }

        for (start, length) in slices {
            let probe = inspectSingleHFSVolume(handle: handle, volumeStart: start, byteCount: length, fileSize: fileSize)
            if combined.volumeName == nil, let name = probe.volumeName {
                combined.volumeName = name
            }
            if combined.machO == nil, let machO = probe.machO {
                combined.machO = machO
            }
            combined.rootNames.formUnion(probe.rootNames)
        }
        return combined
    }

    private static func inspectSingleHFSVolume(
        handle: FileHandle,
        volumeStart: UInt64,
        byteCount: UInt64,
        fileSize: UInt64
    ) -> VolumeProbeResult {
        var res = VolumeProbeResult()
        guard let headerOffset = adding(volumeStart, 1_024),
              let header = read(handle, at: headerOffset, count: 512, fileSize: fileSize),
              let sig = uint16(header, at: 0) else {
            return res
        }

        if sig == hfsPlusSignature || sig == hfsXSignature {
            return inspectHFSPlusVolume(handle: handle, volumeStart: volumeStart, header: header, fileSize: fileSize)
        }

        guard sig == hfsSignature else { return res }

        // Read classic HFS MDB volume name (Pascal string at offset 36).
        let nameLen = Int(header[header.startIndex + 36])
        if nameLen >= 1 && nameLen <= 27 && 37 + nameLen <= header.count {
            let nameBytes = header[(header.startIndex + 37)..<(header.startIndex + 37 + nameLen)]
            if let name = String(data: nameBytes, encoding: .macOSRoman)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                res.volumeName = name
            }
        }

        // Check embedded HFS+ volume inside an HFS wrapper.
        if let embeddedSig = uint16(header, at: 124),
           embeddedSig == hfsPlusSignature || embeddedSig == hfsXSignature,
           let allocBlockSize = uint32(header, at: 20),
           allocBlockSize >= 512,
           UInt64(allocBlockSize).isPowerOfTwo,
           let allocStart = uint16(header, at: 28),
           let embeddedStartBlock = uint16(header, at: 126),
           let embeddedBlockCount = uint16(header, at: 128),
           embeddedBlockCount > 0 {
            let allocBase = UInt64(allocStart) * 512
            let embeddedRel = UInt64(embeddedStartBlock) * UInt64(allocBlockSize)
            if let relStart = adding(allocBase, embeddedRel),
               let embeddedStart = adding(volumeStart, relStart),
               let embeddedHeaderOffset = adding(embeddedStart, 1_024),
               let embeddedHeader = read(handle, at: embeddedHeaderOffset, count: 512, fileSize: fileSize),
               let actualSig = uint16(embeddedHeader, at: 0),
               actualSig == hfsPlusSignature || actualSig == hfsXSignature {
                let inner = inspectHFSPlusVolume(
                    handle: handle,
                    volumeStart: embeddedStart,
                    header: embeddedHeader,
                    fileSize: fileSize
                )
                if let innerName = inner.volumeName, !innerName.isEmpty {
                    res.volumeName = innerName
                }
                res.machO = inner.machO
                res.rootNames.formUnion(inner.rootNames)
            }
        }
        return res
    }

    private static func inspectHFSPlusVolume(
        handle: FileHandle,
        volumeStart: UInt64,
        header: Data,
        fileSize: UInt64
    ) -> VolumeProbeResult {
        var res = VolumeProbeResult()
        guard let blockSize = uint32(header, at: 40),
              blockSize >= 512, blockSize <= 65_536,
              UInt64(blockSize).isPowerOfTwo else {
            return res
        }

        // HFSPlusVolumeHeader.catalogFile (80 bytes) starts at offset 272;
        // first 8 HFSPlusExtentDescriptors start at offset 288.
        var catalogExtents: [(startBlock: UInt32, blockCount: UInt32)] = []
        for i in 0..<8 {
            let off = 288 + i * 8
            guard let sb = uint32(header, at: off),
                  let bc = uint32(header, at: off + 4),
                  bc > 0 else {
                break
            }
            catalogExtents.append((sb, bc))
        }
        guard !catalogExtents.isEmpty else { return res }

        func readCatalogBytes(at catalogByteOffset: UInt64, count: Int) -> Data? {
            var remaining = count
            var logicalPos = catalogByteOffset
            var out = Data()
            out.reserveCapacity(count)
            let bSize = UInt64(blockSize)

            for ext in catalogExtents {
                let extBytes = UInt64(ext.blockCount) * bSize
                if logicalPos >= extBytes {
                    logicalPos -= extBytes
                    continue
                }
                let avail = Int(min(UInt64(remaining), extBytes - logicalPos))
                guard let physBase = adding(volumeStart, UInt64(ext.startBlock) * bSize),
                      let physPos = adding(physBase, logicalPos),
                      let chunk = read(handle, at: physPos, count: avail, fileSize: fileSize) else {
                    return nil
                }
                out.append(chunk)
                remaining -= avail
                logicalPos = 0
                if remaining == 0 { return out }
            }
            return nil
        }

        // Read B-Tree Header Node (node 0, first 128 bytes sufficient for header record).
        guard let headerNode = readCatalogBytes(at: 0, count: 128),
              headerNode[headerNode.startIndex + 8] == 1, // kBTHeaderNode
              let firstLeaf = uint32(headerNode, at: 14 + 10),
              let nodeSizeU16 = uint16(headerNode, at: 14 + 18) else {
            return res
        }
        let nodeSize = Int(nodeSizeU16)
        guard nodeSize >= 512, nodeSize <= 32_768, UInt64(nodeSize).isPowerOfTwo else {
            return res
        }

        var currentNode = firstLeaf
        var visitedNodes = 0
        var seenNodeIDs = Set<UInt32>()

        while currentNode != 0 && visitedNodes < 64 && seenNodeIDs.insert(currentNode).inserted {
            visitedNodes += 1
            guard let nodeData = readCatalogBytes(at: UInt64(currentNode) * UInt64(nodeSize), count: nodeSize),
                  nodeData[nodeData.startIndex + 8] == 0xFF, // kBTLeafNode
                  let nextLeaf = uint32(nodeData, at: 0),
                  let numRecordsU16 = uint16(nodeData, at: 10) else {
                break
            }
            let numRecords = min(Int(numRecordsU16), 512)
            var passedRootDirectory = false

            for recIdx in 0..<numRecords {
                let offsetTablePos = nodeSize - 2 * (recIdx + 1)
                guard let recOffU16 = uint16(nodeData, at: offsetTablePos) else { continue }
                let recOff = Int(recOffU16)
                guard recOff + 8 <= nodeSize,
                      let keyLenU16 = uint16(nodeData, at: recOff),
                      let parentID = uint32(nodeData, at: recOff + 2),
                      let nameUnitCountU16 = uint16(nodeData, at: recOff + 6) else {
                    continue
                }
                if parentID > 2 {
                    passedRootDirectory = true
                    break
                }
                let keyLen = Int(keyLenU16)
                let nameUnits = Int(nameUnitCountU16)
                let nameByteLen = nameUnits * 2
                guard recOff + 8 + nameByteLen <= nodeSize else { continue }

                let nameData = nodeData[(nodeData.startIndex + recOff + 8)..<(nodeData.startIndex + recOff + 8 + nameByteLen)]
                let entryName = String(data: nameData, encoding: .utf16BigEndian)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if parentID == 1 && !entryName.isEmpty && res.volumeName == nil {
                    res.volumeName = entryName
                } else if parentID == 2 && !entryName.isEmpty {
                    let lower = entryName.lowercased()
                    res.rootNames.insert(lower)
                    if lower == "mach_kernel", res.machO == nil {
                        let dataOff = recOff + 2 + keyLen
                        // HFSPlusCatalogFile: recordType == 0x0002; dataFork starts at +88;
                        // first extent startBlock at +104, blockCount at +108.
                        if dataOff + 112 <= nodeSize,
                           uint16(nodeData, at: dataOff) == 0x0002,
                           let startBlock = uint32(nodeData, at: dataOff + 104),
                           let blockCount = uint32(nodeData, at: dataOff + 108),
                           blockCount > 0,
                           let fileOffset = adding(volumeStart, UInt64(startBlock) * UInt64(blockSize)) {
                            let sampleLen = Int(min(UInt64(blockCount) * UInt64(blockSize), 4096))
                            if let sample = read(handle, at: fileOffset, count: sampleLen, fileSize: fileSize) {
                                res.machO = inspectMachOArchitectures(sample)
                            }
                        }
                    }
                }
            }
            if passedRootDirectory { break }
            currentNode = nextLeaf
        }
        return res
    }

    private static func isKnownIntelOnlyOSXLabel(_ lower: String) -> Bool {
        let intelReleases = [
            "snow leopard",
            "10.6",
            "10.7",
            "10.8",
            "10.9",
            "mountain lion",
            "mavericks",
            "yosemite",
            "el capitan",
            "macos sierra",
            "high sierra",
            "mojave",
            "catalina",
            "big sur",
            "monterey",
            "ventura",
            "sonoma",
            "sequoia",
        ]
        if intelReleases.contains(where: { lower.contains($0) }) {
            return true
        }
        if (lower.contains("mac os x") || lower.contains("osx") || lower.contains("os x")) &&
            (lower.contains("intel") || lower.contains("x86_64") || lower.contains("x86")) &&
            !lower.contains("universal") && !lower.contains("ppc") && !lower.contains("powerpc") {
            return true
        }
        return false
    }

    private static func classifyInstaller(
        lowerLabel: String,
        volumeName: String?,
        hasMachKernel: Bool,
        hasOSXSystemDir: Bool,
        hasClassicSystemFolder: Bool,
        hasMacOSROM: Bool,
        machO: MachOArchitectures?
    ) -> (MachineFamily?, String?, String?) {
        if lowerLabel.contains("pippin") || lowerLabel.contains("atmark") || lowerLabel.contains("kinka") {
            let name = volumeName ?? "Apple Pippin"
            return (.pippin, name, "Detected Apple / Bandai Pippin disc.")
        }

        // Mac OS X version patterns
        if lowerLabel.contains("10.5") || lowerLabel.contains("leopard") {
            return (.powerMacG5, "Mac OS X 10.5 Leopard", "Detected Mac OS X 10.5 Leopard (PowerPC) — recommended for Power Mac G5.")
        }
        if lowerLabel.contains("10.4") || lowerLabel.contains("tiger") {
            return (.powerMacG5, "Mac OS X 10.4 Tiger", "Detected Mac OS X 10.4 Tiger (PowerPC) — recommended for Power Mac G5.")
        }
        if lowerLabel.contains("10.3") || lowerLabel.contains("panther") {
            return (.powerMacOSX, "Mac OS X 10.3 Panther", "Detected Mac OS X 10.3 Panther (PowerPC) — recommended for Power Mac G4.")
        }
        if lowerLabel.contains("10.2") || lowerLabel.contains("jaguar") {
            return (.powerMacOSX, "Mac OS X 10.2 Jaguar", "Detected Mac OS X 10.2 Jaguar (PowerPC) — recommended for Power Mac G4.")
        }
        if lowerLabel.contains("10.1") || lowerLabel.contains("puma") {
            return (.powerMacOSX, "Mac OS X 10.1 Puma", "Detected Mac OS X 10.1 (PowerPC) — recommended for Power Mac G4.")
        }
        if lowerLabel.contains("10.0") || lowerLabel.contains("cheetah") {
            return (.powerMacOSX, "Mac OS X 10.0 Cheetah", "Detected Mac OS X 10.0 (PowerPC) — recommended for Power Mac G4.")
        }

        if hasMachKernel || hasOSXSystemDir || lowerLabel.contains("mac os x") || lowerLabel.contains("os x") {
            let archNote = machO?.hasPowerPC64 == true ? "PowerPC 64-bit" : "PowerPC"
            let family: MachineFamily = machO?.hasPowerPC64 == true ? .powerMacG5 : .powerMacOSX
            return (family, volumeName ?? "Mac OS X", "Detected Mac OS X (\(archNote)) — recommended for \(family.label).")
        }

        // Classic Mac OS 9 / 8.5–8.6 (Power Mac G4)
        let ppcClassicVersions: [(String, String)] = [
            ("9.2.2", "Mac OS 9.2.2"),
            ("9.2.1", "Mac OS 9.2.1"),
            ("9.2", "Mac OS 9.2"),
            ("9.1", "Mac OS 9.1"),
            ("9.0.4", "Mac OS 9.0.4"),
            ("9.0", "Mac OS 9.0"),
            ("os 9", "Mac OS 9"),
            ("os9", "Mac OS 9"),
            ("8.6", "Mac OS 8.6"),
            ("8.5", "Mac OS 8.5"),
        ]
        for (needle, label) in ppcClassicVersions where lowerLabel.contains(needle) {
            return (.powerMacG4, label, "Detected \(label) — recommended for Power Mac G4.")
        }

        // Classic 68k System 7.1–8.1 (Quadra 800)
        let m68kVersions: [(String, String)] = [
            ("8.1", "Mac OS 8.1"),
            ("8.0", "Mac OS 8.0"),
            ("7.6.1", "Mac OS 7.6.1"),
            ("7.6", "Mac OS 7.6"),
            ("7.5.5", "System 7.5.5"),
            ("7.5.3", "System 7.5.3"),
            ("7.5", "System 7.5"),
            ("7.1", "System 7.1"),
            ("system 7", "System 7"),
        ]
        for (needle, label) in m68kVersions where lowerLabel.contains(needle) {
            return (.quadra800, label, "Detected \(label) — recommended for Quadra 800.")
        }

        if hasMacOSROM {
            return (.powerMacG4, volumeName ?? "Mac OS 9", "Detected New World Mac OS disc — recommended for Power Mac G4.")
        }
        if hasClassicSystemFolder {
            return (.quadra800, volumeName ?? "Mac OS", "Detected Classic Mac OS System Folder.")
        }
        return (nil, volumeName, nil)
    }

    private static func uint32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[data.startIndex + offset]) |
            (UInt32(data[data.startIndex + offset + 1]) << 8) |
            (UInt32(data[data.startIndex + offset + 2]) << 16) |
            (UInt32(data[data.startIndex + offset + 3]) << 24)
    }
}

private extension UInt64 {
    var isPowerOfTwo: Bool {
        self != 0 && (self & (self - 1)) == 0
    }
}
