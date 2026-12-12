#pragma once
#include "machine.h"
#include <QByteArray>
#include <QJsonObject>
#include <QList>
#include <QString>

namespace Diagnostics {

inline constexpr qint64 kMaxSessionLogBytes = 5LL * 1024 * 1024; // 5 MiB

struct ZipEntry {
  QString name; // UTF-8 forward-slash relative path inside archive
  QByteArray data;
};

// Rotate qemu.log -> qemu.log.1 -> qemu.log.2 inside a .classic bundle.
void rotateSessionLog(const QString &machineFolder);

// Privacy redaction helpers (exposed for unit testing).
QString sanitizeText(const QString &raw, const QString &homeOverride = {},
                     const QString &userOverride = {});
QJsonObject sanitizeConfig(const QJsonObject &config,
                           const QString &homeOverride = {},
                           const QString &userOverride = {});

// Pure C++/zlib PKZIP writer (zero external binaries; works on Win/Linux/macOS).
bool writeZip(const QString &zipPath, const QList<ZipEntry> &entries,
              QString *errorOut = nullptr);

// Build and export a privacy-sanitized diagnostic .zip bundle.
void exportZip(const QString &zipPath, const QList<Model::Machine> &machines,
               const QString &selectedMachineId = {});

} // namespace Diagnostics
