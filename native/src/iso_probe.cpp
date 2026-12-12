#include "iso_probe.h"
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSet>
#include <algorithm>
#include <array>
#include <cstring>
#include <limits>

namespace IsoProbe {

namespace {

constexpr quint32 kCpuTypeX86 = 0x00000007u;
constexpr quint32 kCpuTypeX86_64 = 0x01000007u;
constexpr quint32 kCpuTypePowerPC = 0x00000012u;
constexpr quint32 kCpuTypePowerPC64 = 0x01000012u;

quint16 be16(const QByteArray &b, int off) {
  return (quint16(quint8(b[off])) << 8) | quint16(quint8(b[off + 1]));
}

quint32 be32(const QByteArray &b, int off) {
  return (quint32(quint8(b[off])) << 24) | (quint32(quint8(b[off + 1])) << 16) |
         (quint32(quint8(b[off + 2])) << 8) | quint32(quint8(b[off + 3]));
}

quint64 be64(const QByteArray &b, int off) {
  return (quint64(be32(b, off)) << 32) | quint64(be32(b, off + 4));
}

quint32 le32(const QByteArray &b, int off) {
  return quint32(quint8(b[off])) | (quint32(quint8(b[off + 1])) << 8) |
         (quint32(quint8(b[off + 2])) << 16) |
         (quint32(quint8(b[off + 3])) << 24);
}

quint64 le64(const QByteArray &b, int off) {
  return quint64(le32(b, off)) | (quint64(le32(b, off + 4)) << 32);
}

bool isPowerOfTwo(quint64 v) { return v != 0 && (v & (v - 1)) == 0; }

bool readBytes(QFile &f, quint64 offset, int count, quint64 fileSize,
               QByteArray &out) {
  if (count <= 0 || offset > fileSize || quint64(count) > fileSize - offset ||
      offset > quint64(std::numeric_limits<qint64>::max()))
    return false;
  if (!f.seek(qint64(offset)))
    return false;
  out = f.read(count);
  return out.size() == count;
}

void recordCpuType(MachOInfo &info, quint32 cpu) {
  if (cpu == kCpuTypePowerPC)
    info.hasPowerPC = true;
  else if (cpu == kCpuTypePowerPC64)
    info.hasPowerPC64 = true;
  else if (cpu == kCpuTypeX86)
    info.hasX86 = true;
  else if (cpu == kCpuTypeX86_64)
    info.hasX86_64 = true;
}

struct HfsExtent {
  quint32 startBlock = 0;
  quint32 blockCount = 0;
};

using HfsExtentArray = std::array<HfsExtent, 8>;

bool readHfsForkBytes(QFile &f, quint64 volStart, quint64 volSize,
                      quint32 blockSize, const HfsExtentArray &extents,
                      quint64 forkOffset, int count, quint64 fileSize,
                      QByteArray &out) {
  if (count <= 0 || blockSize < 512)
    return false;
  out.clear();
  out.reserve(count);
  quint64 curForkPos = 0;
  quint64 targetStart = forkOffset;
  int remaining = count;
  for (const auto &ext : extents) {
    if (ext.blockCount == 0 || remaining <= 0)
      break;
    const quint64 extBytes = quint64(ext.blockCount) * quint64(blockSize);
    if (targetStart >= curForkPos + extBytes) {
      curForkPos += extBytes;
      continue;
    }
    const quint64 inExt = targetStart - curForkPos;
    const quint64 avail = extBytes - inExt;
    const int toRead = int(std::min<quint64>(quint64(remaining), avail));
    const quint64 relVolOff =
        quint64(ext.startBlock) * quint64(blockSize) + inExt;
    if (relVolOff + quint64(toRead) > volSize ||
        volStart > std::numeric_limits<quint64>::max() - relVolOff)
      return false;
    QByteArray chunk;
    if (!readBytes(f, volStart + relVolOff, toRead, fileSize, chunk))
      return false;
    out.append(chunk);
    targetStart += quint64(toRead);
    remaining -= toRead;
    curForkPos += extBytes;
  }
  return out.size() == count;
}

struct ProbeState {
  QString volumeName;
  MachOInfo kernel;
  bool hasClassicSystemFolder = false;
  bool hasOSXSystem = false;
  bool hasPippinMarker = false;
};

void inspectHfsPlusVolume(QFile &f, quint64 volStart, quint64 volLen,
                          quint64 fileSize, ProbeState &state) {
  if (volStart > std::numeric_limits<quint64>::max() - 1536)
    return;
  QByteArray vh;
  if (!readBytes(f, volStart + 1024, 512, fileSize, vh))
    return;
  const quint16 sig = be16(vh, 0);
  if (sig != 0x482B && sig != 0x4858)
    return;
  const quint32 blockSize = be32(vh, 40);
  if (blockSize < 512 || blockSize > 65536 || !isPowerOfTwo(blockSize))
    return;
  const quint64 catLogicalSize = be64(vh, 272);
  if (catLogicalSize < 512)
    return;
  HfsExtentArray catExtents{};
  for (int i = 0; i < 8; ++i) {
    catExtents[size_t(i)].startBlock = be32(vh, 288 + i * 8);
    catExtents[size_t(i)].blockCount = be32(vh, 288 + i * 8 + 4);
  }
  QByteArray headerNode;
  if (!readHfsForkBytes(f, volStart, volLen, blockSize, catExtents, 0, 512,
                        fileSize, headerNode))
    return;
  if (quint8(headerNode[8]) != 1) // kBTHeaderNode
    return;
  const quint32 firstLeaf = be32(headerNode, 24);
  const quint16 nodeSize = be16(headerNode, 32);
  if (nodeSize < 512 || nodeSize > 32768 || !isPowerOfTwo(nodeSize) ||
      firstLeaf == 0)
    return;

  QSet<quint32> visited;
  quint32 curNode = firstLeaf;
  for (int iter = 0; iter < 256 && curNode != 0; ++iter) {
    if (visited.contains(curNode))
      break;
    visited.insert(curNode);
    const quint64 nodeOffset = quint64(curNode) * quint64(nodeSize);
    if (nodeOffset + quint64(nodeSize) > catLogicalSize)
      break;
    QByteArray node;
    if (!readHfsForkBytes(f, volStart, volLen, blockSize, catExtents,
                          nodeOffset, int(nodeSize), fileSize, node))
      break;
    const quint32 fLink = be32(node, 0);
    const qint8 kind = qint8(node[8]);
    const quint16 numRecs = be16(node, 10);
    if (kind != -1) // kBTLeafNode
      break;
    bool sawParentLE2 = false;
    for (quint16 r = 0; r < numRecs; ++r) {
      const int ptrOff = int(nodeSize) - 2 * int(r + 1);
      if (ptrOff < 14 || ptrOff + 2 > node.size())
        break;
      const int recOff = int(be16(node, ptrOff));
      if (recOff < 14 || recOff + 8 > node.size())
        continue;
      const quint16 keyLen = be16(node, recOff);
      if (keyLen < 6 || recOff + 2 + int(keyLen) + 2 > node.size())
        continue;
      const quint32 parentId = be32(node, recOff + 2);
      if (parentId <= 2)
        sawParentLE2 = true;
      else
        continue;
      const quint16 nameChars = be16(node, recOff + 6);
      if (recOff + 8 + int(nameChars) * 2 > recOff + 2 + int(keyLen))
        continue;
      QString entryName;
      entryName.reserve(nameChars);
      for (quint16 c = 0; c < nameChars; ++c)
        entryName.append(QChar(be16(node, recOff + 8 + int(c) * 2)));
      const int payloadOff = recOff + 2 + int(keyLen);
      const quint16 recType = be16(node, payloadOff);
      if (parentId == 1 && recType == 0x0001 && !entryName.isEmpty() &&
          state.volumeName.isEmpty()) {
        state.volumeName = entryName.trimmed();
      } else if (parentId == 2) {
        if (recType == 0x0001) { // Folder
          if (entryName.compare(QLatin1String("System Folder"),
                                Qt::CaseInsensitive) == 0)
            state.hasClassicSystemFolder = true;
          else if (entryName.compare(QLatin1String("System"),
                                     Qt::CaseInsensitive) == 0)
            state.hasOSXSystem = true;
        } else if (recType == 0x0002) { // File
          if (entryName.compare(QLatin1String("mach_kernel"),
                                Qt::CaseInsensitive) == 0 ||
              entryName.compare(QLatin1String("mach_kernel.ctfsys"),
                                Qt::CaseInsensitive) == 0) {
            if (payloadOff + 168 <= node.size()) {
              HfsExtentArray kExt{};
              for (int i = 0; i < 8; ++i) {
                kExt[size_t(i)].startBlock = be32(node, payloadOff + 104 + i * 8);
                kExt[size_t(i)].blockCount =
                    be32(node, payloadOff + 104 + i * 8 + 4);
              }
              const quint64 kLen = be64(node, payloadOff + 88);
              const int want = int(std::min<quint64>(kLen, 4096));
              QByteArray kHead;
              if (want >= 8 &&
                  readHfsForkBytes(f, volStart, volLen, blockSize, kExt, 0,
                                   want, fileSize, kHead)) {
                const MachOInfo m = analyzeMachOHeader(kHead);
                if (m.valid)
                  state.kernel = m;
              }
            }
          }
        }
        const QString lower = entryName.toLower();
        if (lower.contains(QLatin1String("pippin")) ||
            lower.contains(QLatin1String("atmark")) ||
            lower.contains(QLatin1String("kinka")))
          state.hasPippinMarker = true;
      }
    }
    if (!sawParentLE2)
      break;
    curNode = fLink;
  }
}

void inspectHfsOrWrapper(QFile &f, quint64 volStart, quint64 volLen,
                         quint64 fileSize, ProbeState &state) {
  if (volStart > std::numeric_limits<quint64>::max() - 1536)
    return;
  QByteArray hdr;
  if (!readBytes(f, volStart + 1024, 512, fileSize, hdr))
    return;
  const quint16 sig = be16(hdr, 0);
  if (sig == 0x482B || sig == 0x4858) {
    inspectHfsPlusVolume(f, volStart, volLen, fileSize, state);
    return;
  }
  if (sig != 0x4244)
    return;
  const quint8 nameLen = quint8(hdr[36]);
  if (nameLen > 0 && nameLen <= 27 && state.volumeName.isEmpty()) {
    state.volumeName =
        QString::fromLatin1(hdr.constData() + 37, int(nameLen)).trimmed();
  }
  if (be32(hdr, 92) != 0)
    state.hasClassicSystemFolder = true;
  const quint16 embSig = be16(hdr, 124);
  if (embSig == 0x482B || embSig == 0x4858) {
    const quint32 allocBlockSize = be32(hdr, 20);
    const quint16 allocStart = be16(hdr, 28);
    const quint16 embStartBlock = be16(hdr, 126);
    const quint16 embBlockCount = be16(hdr, 128);
    if (allocBlockSize >= 512 && isPowerOfTwo(allocBlockSize) &&
        embBlockCount > 0) {
      const quint64 relStart = quint64(allocStart) * 512ULL +
                               quint64(embStartBlock) * quint64(allocBlockSize);
      const quint64 embLen = quint64(embBlockCount) * quint64(allocBlockSize);
      if (relStart <= volLen && embLen <= volLen - relStart &&
          volStart <= std::numeric_limits<quint64>::max() - relStart) {
        inspectHfsPlusVolume(f, volStart + relStart, embLen, fileSize, state);
      }
    }
  }
}

void inspectIso9660(QFile &f, quint64 fileSize, ProbeState &state) {
  QByteArray pvd;
  if (!readBytes(f, 16ULL * 2048ULL, 2048, fileSize, pvd))
    return;
  if (quint8(pvd[0]) != 1 || std::memcmp(pvd.constData() + 1, "CD001", 5) != 0)
    return;
  const QString isoVol = QString::fromLatin1(pvd.constData() + 40, 32).trimmed();
  if (!isoVol.isEmpty() && state.volumeName.isEmpty())
    state.volumeName = isoVol;
  const quint32 rootLba = le32(pvd, 156 + 2);
  const quint32 rootLen = le32(pvd, 156 + 10);
  if (rootLba == 0 || rootLen == 0)
    return;
  const int toRead = int(std::min<quint32>(rootLen, 65536));
  QByteArray dirData;
  if (!readBytes(f, quint64(rootLba) * 2048ULL, toRead, fileSize, dirData))
    return;
  int pos = 0;
  while (pos < dirData.size()) {
    const quint8 recLen = quint8(dirData[pos]);
    if (recLen == 0) {
      const int nextSector = ((pos / 2048) + 1) * 2048;
      if (nextSector >= dirData.size())
        break;
      pos = nextSector;
      continue;
    }
    if (recLen < 34 || pos + int(recLen) > dirData.size())
      break;
    const quint8 flags = quint8(dirData[pos + 25]);
    const quint8 nameLen = quint8(dirData[pos + 32]);
    if (33 + int(nameLen) <= int(recLen)) {
      QString entry =
          QString::fromLatin1(dirData.constData() + pos + 33, int(nameLen));
      const int semi = entry.indexOf(';');
      if (semi >= 0)
        entry.truncate(semi);
      if (entry.compare(QLatin1String("mach_kernel"), Qt::CaseInsensitive) == 0 &&
          !(flags & 0x02)) {
        const quint32 extLba = le32(dirData, pos + 2);
        const quint32 extLen = le32(dirData, pos + 10);
        const int want = int(std::min<quint32>(extLen, 4096));
        QByteArray kHead;
        if (want >= 8 &&
            readBytes(f, quint64(extLba) * 2048ULL, want, fileSize, kHead)) {
          const MachOInfo m = analyzeMachOHeader(kHead);
          if (m.valid && !state.kernel.valid)
            state.kernel = m;
        }
      } else if (entry.compare(QLatin1String("System"), Qt::CaseInsensitive) ==
                     0 &&
                 (flags & 0x02)) {
        state.hasOSXSystem = true;
      } else if (entry.compare(QLatin1String("System Folder"),
                               Qt::CaseInsensitive) == 0 &&
                 (flags & 0x02)) {
        state.hasClassicSystemFolder = true;
      }
    }
    pos += int(recLen);
  }
}

void inspectApm(QFile &f, quint64 fileSize, ProbeState &state) {
  QByteArray blk0;
  if (!readBytes(f, 0, 512, fileSize, blk0))
    return;
  QList<quint64> blockSizes;
  if (be16(blk0, 0) == 0x4552) {
    const quint64 declared = be16(blk0, 2);
    if (declared >= 512 && declared <= 4096 && isPowerOfTwo(declared))
      blockSizes << declared;
  }
  if (!blockSizes.contains(2048))
    blockSizes << 2048;
  if (!blockSizes.contains(512))
    blockSizes << 512;

  for (quint64 bs : blockSizes) {
    QByteArray first;
    if (!readBytes(f, bs, 512, fileSize, first) || be16(first, 0) != 0x504D)
      continue;
    const quint32 count = qMin<quint32>(be32(first, 4), 256);
    for (quint32 i = 1; i <= count; ++i) {
      QByteArray ent;
      if (!readBytes(f, bs * quint64(i), 512, fileSize, ent) ||
          be16(ent, 0) != 0x504D)
        continue;
      QByteArray rawType = ent.mid(48, 32);
      const int nul = rawType.indexOf('\0');
      if (nul >= 0)
        rawType.truncate(nul);
      const QString type = QString::fromLatin1(rawType);
      if (type == QLatin1String("Apple_HFS") ||
          type == QLatin1String("Apple_HFSX")) {
        const quint64 pStart = bs * quint64(be32(ent, 8));
        const quint64 pLen = bs * quint64(be32(ent, 12));
        if (pStart < fileSize && pLen >= 1536)
          inspectHfsOrWrapper(f, pStart, pLen, fileSize, state);
      }
    }
    return;
  }
}

void inspectGpt(QFile &f, quint64 fileSize, ProbeState &state) {
  QByteArray hdr;
  if (!readBytes(f, 512, 92, fileSize, hdr))
    return;
  if (std::memcmp(hdr.constData(), "EFI PART", 8) != 0)
    return;
  constexpr quint64 kMaxLba = std::numeric_limits<quint64>::max() / 512ULL;
  const quint64 entriesLba = le64(hdr, 72);
  const quint32 numEntries = qMin<quint32>(le32(hdr, 80), 128);
  const quint32 entrySize = le32(hdr, 84);
  if (entrySize < 128 || entrySize > 1024 || entriesLba > kMaxLba)
    return;
  const quint64 tableBase = entriesLba * 512ULL;
  static const unsigned char kAppleHfsGuid[16] = {
      0x00, 0x53, 0x46, 0x48, 0x00, 0x00, 0xAA, 0x11,
      0xAA, 0x11, 0x00, 0x30, 0x65, 0x43, 0xEC, 0xAC};
  for (quint32 i = 0; i < numEntries; ++i) {
    const quint64 delta = quint64(i) * quint64(entrySize);
    if (delta > std::numeric_limits<quint64>::max() - tableBase)
      break;
    QByteArray ent;
    const quint64 off = tableBase + delta;
    if (!readBytes(f, off, 128, fileSize, ent))
      break;
    if (std::memcmp(ent.constData(), kAppleHfsGuid, 16) != 0)
      continue;
    const quint64 firstLba = le64(ent, 32);
    const quint64 lastLba = le64(ent, 40);
    if (lastLba >= firstLba && firstLba <= kMaxLba && lastLba <= kMaxLba &&
        (lastLba - firstLba) < kMaxLba) {
      const quint64 pStart = firstLba * 512ULL;
      const quint64 pLen = (lastLba - firstLba + 1ULL) * 512ULL;
      if (pStart < fileSize && pLen >= 1536)
        inspectHfsOrWrapper(f, pStart, pLen, fileSize, state);
    }
  }
}

} // namespace

MachOInfo analyzeMachOHeader(const QByteArray &data) {
  MachOInfo info;
  if (data.size() < 8)
    return info;
  const quint32 magicBE = be32(data, 0);
  if (magicBE == 0xFEEDFACEu || magicBE == 0xFEEDFACFu) {
    info.valid = true;
    recordCpuType(info, be32(data, 4));
    return info;
  }
  if (magicBE == 0xCEFAEDFEu || magicBE == 0xCFFAEDFEu) {
    info.valid = true;
    recordCpuType(info, le32(data, 4));
    return info;
  }
  if (magicBE == 0xCAFEBABEu || magicBE == 0xCAFEBABFu) {
    const quint32 nfat = be32(data, 4);
    // Reject Java .class files (where bytes 4..7 are minor/major version >= 45).
    if (nfat == 0 || nfat > 16)
      return info;
    const int stride = (magicBE == 0xCAFEBABFu) ? 32 : 20;
    if (data.size() < 8 + int(nfat) * stride)
      return info;
    info.valid = true;
    for (quint32 i = 0; i < nfat; ++i)
      recordCpuType(info, be32(data, 8 + int(i) * stride));
    return info;
  }
  if (magicBE == 0xBEBAFECAu || magicBE == 0xBFBAFECAu) {
    const quint32 nfat = le32(data, 4);
    if (nfat == 0 || nfat > 16)
      return info;
    const int stride = (magicBE == 0xBFBAFECAu) ? 32 : 20;
    if (data.size() < 8 + int(nfat) * stride)
      return info;
    info.valid = true;
    for (quint32 i = 0; i < nfat; ++i)
      recordCpuType(info, le32(data, 8 + int(i) * stride));
    return info;
  }
  return info;
}

Result inspect(const QString &filePath) {
  Result res;
  QFile f(filePath);
  if (!f.open(QFile::ReadOnly))
    return res;
  const qint64 rawSize = f.size();
  if (rawSize < 512)
    return res;
  const quint64 fileSize = quint64(rawSize);

  ProbeState state;
  inspectApm(f, fileSize, state);
  if (!state.kernel.valid)
    inspectGpt(f, fileSize, state);
  if (!state.kernel.valid && state.volumeName.isEmpty())
    inspectHfsOrWrapper(f, 0, fileSize, fileSize, state);
  inspectIso9660(f, fileSize, state);

  res.volumeName = state.volumeName;
  res.hasClassicSystemFolder = state.hasClassicSystemFolder;
  res.hasOSXSystem = state.hasOSXSystem;
  res.hasPowerPCKernel = state.kernel.valid && state.kernel.anyPowerPC();
  res.hasIntelKernel = state.kernel.valid && state.kernel.anyIntel();

  const QString combined =
      (state.volumeName + QLatin1Char(' ') + QFileInfo(filePath).completeBaseName())
          .toLower();

  // 1. Direct mach_kernel Intel-only check (highest priority)
  if (res.hasIntelKernel && !res.hasPowerPCKernel) {
    res.recognized = true;
    res.isIntelOnlyOSX = true;
    res.warning = QStringLiteral(
        "This Mac OS X disc contains an Intel-only kernel (x86/x86_64) with no "
        "PowerPC slice and cannot boot on ClassicMac. Choose a PowerPC or "
        "Universal Mac OS X 10.2–10.5 install disc.");
    res.summary = QStringLiteral("Intel-only Mac OS X disc (unsupported)");
    return res;
  }

  // 2. Known Intel-only macOS versions by name/volume when kernel wasn't readable
  static const QRegularExpression intelOnlyRe(
      QStringLiteral("\\b(?:10\\.(?:6|7|8|9|1[0-5])|snow\\s*leopard|mountain\\s*lion|"
                     "mavericks|yosemite|el\\s*capitan|sierra|mojave|catalina)\\b|"
                     "\\b(?:intel\\s*only|x86_64|i386)\\b"),
      QRegularExpression::CaseInsensitiveOption);
  if (!res.hasPowerPCKernel && intelOnlyRe.match(combined).hasMatch()) {
    res.recognized = true;
    res.isIntelOnlyOSX = true;
    res.warning = QStringLiteral(
        "This disc appears to be an Intel-only Mac OS X installer (10.6+ or "
        "x86-only), which cannot boot on PowerPC Macs. Choose a PowerPC Mac OS X "
        "10.2–10.5 install disc.");
    res.summary = QStringLiteral("Intel-only Mac OS X disc (unsupported)");
    return res;
  }

  // 3. PowerPC Mac OS X kernel or explicit OS X markers
  if (res.hasPowerPCKernel || state.hasOSXSystem ||
      combined.contains(QLatin1String("mac os x")) ||
      combined.contains(QLatin1String("macosx")) ||
      combined.contains(QLatin1String("os x")) ||
      combined.contains(QLatin1String("leopard")) ||
      combined.contains(QLatin1String("tiger")) ||
      combined.contains(QLatin1String("panther")) ||
      combined.contains(QLatin1String("jaguar")) ||
      QRegularExpression(QStringLiteral("\\b10\\.[0-5]\\b")).match(combined).hasMatch()) {
    res.recognized = true;
    const bool isLeopard = combined.contains(QLatin1String("leopard")) ||
                           combined.contains(QLatin1String("10.5"));
    const bool isTiger = combined.contains(QLatin1String("tiger")) ||
                         combined.contains(QLatin1String("10.4"));
    const bool isPanther = combined.contains(QLatin1String("panther")) ||
                           combined.contains(QLatin1String("10.3"));
    const bool isJaguar = combined.contains(QLatin1String("jaguar")) ||
                          combined.contains(QLatin1String("10.2"));
    const bool mentionsG5 = combined.contains(QLatin1String("g5")) ||
                            combined.contains(QLatin1String("970"));
    if (isLeopard || mentionsG5) {
      res.suggestedFamily = QStringLiteral("powerMacG5");
      res.suggestedName = isLeopard ? QStringLiteral("Mac OS X 10.5 Leopard")
                          : isTiger ? QStringLiteral("Mac OS X 10.4 Tiger (G5)")
                                    : QStringLiteral("Power Mac G5");
    } else {
      res.suggestedFamily = QStringLiteral("powerMacOSX");
      res.suggestedName = isTiger     ? QStringLiteral("Mac OS X 10.4 Tiger")
                          : isPanther ? QStringLiteral("Mac OS X 10.3 Panther")
                          : isJaguar  ? QStringLiteral("Mac OS X 10.2 Jaguar")
                                      : QStringLiteral("Mac OS X");
    }
    const QString archNote = res.hasPowerPCKernel
                                 ? (res.hasIntelKernel ? QStringLiteral("Universal PowerPC/Intel")
                                                       : QStringLiteral("PowerPC"))
                                 : QStringLiteral("Mac OS X");
    res.summary = QStringLiteral("Detected %1 installer (%2)")
                      .arg(res.suggestedName, archNote);
    return res;
  }

  // 4. Pippin discs
  if (state.hasPippinMarker || combined.contains(QLatin1String("pippin")) ||
      combined.contains(QLatin1String("atmark")) ||
      combined.contains(QLatin1String("bandai"))) {
    res.recognized = true;
    res.suggestedFamily = QStringLiteral("pippin");
    res.suggestedName = QStringLiteral("Apple Pippin");
    res.summary = QStringLiteral("Detected Apple / Bandai Pippin disc");
    return res;
  }

  // 5. 68k System 7 / Mac OS 8.0-8.1 -> Quadra 800
  if (QRegularExpression(
          QStringLiteral("\\b(?:system\\s*7|7\\.[0156]|mac\\s*os\\s*8\\.[01]|8\\.0|8\\.1|quadra)\\b"),
          QRegularExpression::CaseInsensitiveOption)
          .match(combined)
          .hasMatch()) {
    res.recognized = true;
    res.suggestedFamily = QStringLiteral("quadra800");
    if (combined.contains(QLatin1String("8.1")))
      res.suggestedName = QStringLiteral("Mac OS 8.1");
    else if (combined.contains(QLatin1String("8.0")))
      res.suggestedName = QStringLiteral("Mac OS 8.0");
    else if (combined.contains(QLatin1String("7.6")))
      res.suggestedName = QStringLiteral("Mac OS 7.6");
    else if (combined.contains(QLatin1String("7.5")))
      res.suggestedName = QStringLiteral("System 7.5");
    else
      res.suggestedName = QStringLiteral("Quadra 800");
    res.summary = QStringLiteral("Detected %1 (68k Quadra 800)").arg(res.suggestedName);
    return res;
  }

  // 6. PowerPC Classic Mac OS 8.5-9.2.2 -> Power Mac G4
  if (QRegularExpression(
          QStringLiteral("\\b(?:mac\\s*os\\s*9|os\\s*9|9\\.[012]|8\\.[56]|power\\s*mac)\\b"),
          QRegularExpression::CaseInsensitiveOption)
          .match(combined)
          .hasMatch() ||
      state.hasClassicSystemFolder) {
    res.recognized = true;
    res.suggestedFamily = QStringLiteral("powerMacG4");
    if (combined.contains(QLatin1String("9.2")))
      res.suggestedName = QStringLiteral("Mac OS 9.2");
    else if (combined.contains(QLatin1String("9.1")))
      res.suggestedName = QStringLiteral("Mac OS 9.1");
    else if (combined.contains(QLatin1String("9.0")))
      res.suggestedName = QStringLiteral("Mac OS 9.0");
    else if (combined.contains(QLatin1String("8.6")))
      res.suggestedName = QStringLiteral("Mac OS 8.6");
    else if (combined.contains(QLatin1String("8.5")))
      res.suggestedName = QStringLiteral("Mac OS 8.5");
    else if (!state.volumeName.isEmpty())
      res.suggestedName = state.volumeName.left(60);
    else
      res.suggestedName = QStringLiteral("Mac OS 9");
    res.summary = QStringLiteral("Detected %1 (Power Mac G4)").arg(res.suggestedName);
    return res;
  }

  if (!state.volumeName.isEmpty()) {
    res.summary = QStringLiteral("Volume: %1").arg(state.volumeName);
  }
  return res;
}

} // namespace IsoProbe
