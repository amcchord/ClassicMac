#pragma once
#include <QByteArray>
#include <QString>

namespace IsoProbe {

struct MachOInfo {
  bool valid = false;
  bool hasPowerPC = false;
  bool hasPowerPC64 = false;
  bool hasX86 = false;
  bool hasX86_64 = false;
  bool anyPowerPC() const { return hasPowerPC || hasPowerPC64; }
  bool anyIntel() const { return hasX86 || hasX86_64; }
};

struct Result {
  bool recognized = false;
  bool isIntelOnlyOSX = false;
  bool hasPowerPCKernel = false;
  bool hasIntelKernel = false;
  bool hasClassicSystemFolder = false;
  bool hasOSXSystem = false;
  QString volumeName;
  QString suggestedFamily;
  QString suggestedName;
  QString summary;
  QString warning;
};

// Pure helper exposed for unit testing.
MachOInfo analyzeMachOHeader(const QByteArray &data);

// Inspect an optical/disk image (.iso, .cdr, .toast, .dmg, .img) to detect
// macOS/Classic Mac OS family, volume label, and Intel-only mach_kernel discs.
Result inspect(const QString &filePath);

} // namespace IsoProbe
