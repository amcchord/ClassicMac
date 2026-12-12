#include "diagnostics.h"
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSysInfo>
#include <QtEndian>
#include <algorithm>
#include <cstring>
#include <zlib.h>

namespace Diagnostics {

namespace {

void appendLe16(QByteArray &buf, quint16 v) {
  buf.append(char(v & 0xffu));
  buf.append(char((v >> 8) & 0xffu));
}

void appendLe32(QByteArray &buf, quint32 v) {
  buf.append(char(v & 0xffu));
  buf.append(char((v >> 8) & 0xffu));
  buf.append(char((v >> 16) & 0xffu));
  buf.append(char((v >> 24) & 0xffu));
}

bool deflateRaw(const QByteArray &in, QByteArray &out) {
  out.clear();
  if (in.isEmpty())
    return false;
  z_stream zs{};
  if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8,
                   Z_DEFAULT_STRATEGY) != Z_OK)
    return false;
  zs.next_in = reinterpret_cast<Bytef *>(const_cast<char *>(in.constData()));
  zs.avail_in = static_cast<uInt>(in.size());
  char chunk[32768];
  int ret = Z_OK;
  while (ret == Z_OK) {
    zs.next_out = reinterpret_cast<Bytef *>(chunk);
    zs.avail_out = sizeof(chunk);
    ret = deflate(&zs, Z_FINISH);
    const int produced = int(sizeof(chunk) - zs.avail_out);
    if (produced > 0)
      out.append(chunk, produced);
  }
  deflateEnd(&zs);
  return ret == Z_STREAM_END && out.size() < in.size();
}

QString redactPathPreserveLeaf(const QString &rawPath) {
  const QString trimmed = rawPath.trimmed();
  if (trimmed.isEmpty())
    return {};
  if (Model::isHostOpticalPath(trimmed))
    return trimmed;
  QString norm = trimmed;
  norm.replace('\\', '/');
  while (norm.endsWith('/') && norm.size() > 1)
    norm.chop(1);
  const int slash = norm.lastIndexOf('/');
  const QString leaf = slash >= 0 ? norm.mid(slash + 1) : norm;
  if (leaf.isEmpty())
    return QStringLiteral("<REDACTED_PATH>");
  return QStringLiteral("<REDACTED_PATH>/") + leaf;
}

QString safeArchiveSlug(const QString &name, int index) {
  QString s = name.trimmed();
  s.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9._-]+")),
            QStringLiteral("_"));
  s.remove(QRegularExpression(QStringLiteral("^[_.-]+|[_.-]+$")));
  if (s.isEmpty())
    s = QStringLiteral("machine-%1").arg(index + 1);
  return s.left(48);
}

QByteArray readLogTail(const QString &path, qint64 maxBytes) {
  QFile f(path);
  if (!f.open(QFile::ReadOnly))
    return {};
  const qint64 size = f.size();
  if (size > maxBytes)
    f.seek(size - maxBytes);
  return f.read(maxBytes);
}

} // namespace

void rotateSessionLog(const QString &machineFolder) {
  if (machineFolder.isEmpty() || !QFileInfo(machineFolder).isDir())
    return;
  const QString log0 = machineFolder + QStringLiteral("/qemu.log");
  const QString log1 = machineFolder + QStringLiteral("/qemu.log.1");
  const QString log2 = machineFolder + QStringLiteral("/qemu.log.2");
  if (QFileInfo::exists(log2))
    QFile::remove(log2);
  if (QFileInfo::exists(log1))
    QFile::rename(log1, log2);
  if (QFileInfo::exists(log0))
    QFile::rename(log0, log1);
}

QString sanitizeText(const QString &raw, const QString &homeOverride,
                     const QString &userOverride) {
  QString out = raw;
  if (out.isEmpty())
    return out;

  const QString home =
      homeOverride.isEmpty() ? QDir::homePath() : homeOverride;
  if (!home.isEmpty() && home != QLatin1String("/")) {
    QString homeFwd = home;
    homeFwd.replace('\\', '/');
    while (homeFwd.endsWith('/') && homeFwd.size() > 1)
      homeFwd.chop(1);
    QString homeBack = homeFwd;
    homeBack.replace('/', '\\');
    out.replace(homeFwd, QStringLiteral("<HOME>"), Qt::CaseInsensitive);
    if (homeBack != homeFwd)
      out.replace(homeBack, QStringLiteral("<HOME>"), Qt::CaseInsensitive);
  }

  // Generic OS home-directory path redaction even if logs came from another user/OS.
  static const QRegularExpression unixHomeRe(
      QStringLiteral("(?:/Users|/home)/[^/\\s\"':;,<>]+"));
  out.replace(unixHomeRe, QStringLiteral("<HOME>"));
  static const QRegularExpression winHomeRe(
      QStringLiteral("[A-Za-z]:[/\\\\]Users[/\\\\][^/\\\\\\s\"':;,<>]+"),
      QRegularExpression::CaseInsensitiveOption);
  out.replace(winHomeRe, QStringLiteral("<HOME>"));

  // Redact explicit username tokens when safely distinguishable (>= 3 chars).
  QString user = userOverride;
  if (user.isEmpty()) {
    user = qEnvironmentVariable("USER");
    if (user.isEmpty())
      user = qEnvironmentVariable("USERNAME");
    if (user.isEmpty())
      user = qEnvironmentVariable("LOGNAME");
  }
  user = user.trimmed();
  if (user.size() >= 3) {
    const QRegularExpression userRe(
        QStringLiteral("(?<![A-Za-z0-9_])") + QRegularExpression::escape(user) +
            QStringLiteral("(?![A-Za-z0-9_])"),
        QRegularExpression::CaseInsensitiveOption);
    out.replace(userRe, QStringLiteral("<USER>"));
  }

  // Redact host machine name when non-generic.
  const QString hostName = QSysInfo::machineHostName().trimmed();
  if (hostName.size() >= 3 &&
      hostName.compare(QLatin1String("localhost"), Qt::CaseInsensitive) != 0 &&
      hostName.compare(QLatin1String("localhost.localdomain"),
                       Qt::CaseInsensitive) != 0) {
    const QRegularExpression hostRe(
        QStringLiteral("(?<![A-Za-z0-9_])") +
            QRegularExpression::escape(hostName) +
            QStringLiteral("(?![A-Za-z0-9_])"),
        QRegularExpression::CaseInsensitiveOption);
    out.replace(hostRe, QStringLiteral("<HOST>"));
    const QString shortHost = hostName.section('.', 0, 0).trimmed();
    if (shortHost.size() >= 3 && shortHost != hostName &&
        shortHost.compare(QLatin1String("localhost"), Qt::CaseInsensitive) != 0) {
      const QRegularExpression shortHostRe(
          QStringLiteral("(?<![A-Za-z0-9_])") +
              QRegularExpression::escape(shortHost) +
              QStringLiteral("(?![A-Za-z0-9_])"),
          QRegularExpression::CaseInsensitiveOption);
      out.replace(shortHostRe, QStringLiteral("<HOST>"));
    }
  }

  // Redact VNC password JSON values if ever captured.
  static const QRegularExpression passRe(
      QStringLiteral("(\"password\"\\s*:\\s*\")[^\"]*(\")"),
      QRegularExpression::CaseInsensitiveOption);
  out.replace(passRe, QStringLiteral("\\1<REDACTED>\\2"));

  return out;
}

QJsonObject sanitizeConfig(const QJsonObject &config,
                           const QString &homeOverride,
                           const QString &userOverride) {
  QJsonObject clean = config;
  for (auto pathKey : {"sharedFolderPath", "cdImagePath", "floppyImagePath",
                       "pippinROMPath", "g5GraphicsROMPath"}) {
    if (clean.contains(pathKey) && clean[pathKey].isString()) {
      const QString val = clean[pathKey].toString();
      if (!val.isEmpty())
        clean[pathKey] = redactPathPreserveLeaf(val);
    }
  }
  if (clean.contains("extraDiskPaths") && clean["extraDiskPaths"].isArray()) {
    QJsonArray arr;
    for (const auto &entry : clean["extraDiskPaths"].toArray()) {
      if (entry.isString())
        arr.append(redactPathPreserveLeaf(entry.toString()));
    }
    clean["extraDiskPaths"] = arr;
  }
  if (clean.contains("printerName") && clean["printerName"].isString()) {
    const QString p = clean["printerName"].toString();
    if (!p.isEmpty() && p != QLatin1String("pdf"))
      clean["printerName"] = QStringLiteral("<REDACTED_PRINTER>");
  }
  if (clean.contains("networkMACAddress") &&
      clean["networkMACAddress"].isString()) {
    const QString mac = clean["networkMACAddress"].toString();
    if (!mac.isEmpty())
      clean["networkMACAddress"] = mac.left(8) + QStringLiteral(":xx:xx:xx");
  }
  for (auto it = clean.begin(); it != clean.end(); ++it) {
    if (it.value().isString()) {
      it.value() = sanitizeText(it.value().toString(), homeOverride, userOverride);
    }
  }
  return clean;
}

bool writeZip(const QString &zipPath, const QList<ZipEntry> &entries,
              QString *errorOut) {
  QSaveFile out(zipPath);
  if (!out.open(QFile::WriteOnly)) {
    if (errorOut)
      *errorOut = QStringLiteral("Cannot open diagnostic archive for writing.");
    return false;
  }

  struct CentralRec {
    QByteArray nameUtf8;
    quint16 method = 0;
    quint32 crc = 0;
    quint32 compSize = 0;
    quint32 uncompSize = 0;
    quint32 localHeaderOffset = 0;
  };
  QList<CentralRec> central;
  central.reserve(entries.size());

  const QDateTime nowUtc = QDateTime::currentDateTimeUtc();
  const QDate d = nowUtc.date();
  const QTime t = nowUtc.time();
  const quint16 dosTime = quint16(((t.hour() & 0x1f) << 11) |
                                  ((t.minute() & 0x3f) << 5) |
                                  ((t.second() / 2) & 0x1f));
  const quint16 dosDate = quint16(
      ((std::clamp(d.year() - 1980, 0, 127) & 0x7f) << 9) |
      ((d.month() & 0x0f) << 5) | (d.day() & 0x1f));

  quint64 offset = 0;
  for (const auto &entry : entries) {
    QString cleanName = entry.name;
    cleanName.replace('\\', '/');
    while (cleanName.startsWith('/'))
      cleanName.remove(0, 1);
    const QByteArray nameUtf8 = cleanName.toUtf8();
    const quint32 crc = static_cast<quint32>(
        ::crc32(0L, reinterpret_cast<const Bytef *>(entry.data.constData()),
                static_cast<uInt>(entry.data.size())));
    QByteArray payload;
    quint16 method = 0; // STORE
    if (deflateRaw(entry.data, payload)) {
      method = 8; // DEFLATE
    } else {
      payload = entry.data;
    }

    QByteArray lfh;
    lfh.reserve(30 + nameUtf8.size());
    appendLe32(lfh, 0x04034b50u); // Local file header signature
    appendLe16(lfh, 20);          // Version needed (2.0)
    appendLe16(lfh, 0x0800);      // UTF-8 filename flag
    appendLe16(lfh, method);
    appendLe16(lfh, dosTime);
    appendLe16(lfh, dosDate);
    appendLe32(lfh, crc);
    appendLe32(lfh, quint32(payload.size()));
    appendLe32(lfh, quint32(entry.data.size()));
    appendLe16(lfh, quint16(nameUtf8.size()));
    appendLe16(lfh, 0); // Extra length
    lfh.append(nameUtf8);

    if (out.write(lfh) != lfh.size() || out.write(payload) != payload.size()) {
      if (errorOut)
        *errorOut = QStringLiteral("Failed while writing diagnostic archive.");
      return false;
    }

    CentralRec rec;
    rec.nameUtf8 = nameUtf8;
    rec.method = method;
    rec.crc = crc;
    rec.compSize = quint32(payload.size());
    rec.uncompSize = quint32(entry.data.size());
    rec.localHeaderOffset = quint32(offset);
    central.append(rec);
    offset += quint64(lfh.size()) + quint64(payload.size());
  }

  const quint32 cdOffset = quint32(offset);
  QByteArray cdBuf;
  for (const auto &rec : central) {
    appendLe32(cdBuf, 0x02014b50u); // Central directory header signature
    appendLe16(cdBuf, 0x0314);      // Version made by (Unix, 2.0)
    appendLe16(cdBuf, 20);          // Version needed
    appendLe16(cdBuf, 0x0800);      // UTF-8 flag
    appendLe16(cdBuf, rec.method);
    appendLe16(cdBuf, dosTime);
    appendLe16(cdBuf, dosDate);
    appendLe32(cdBuf, rec.crc);
    appendLe32(cdBuf, rec.compSize);
    appendLe32(cdBuf, rec.uncompSize);
    appendLe16(cdBuf, quint16(rec.nameUtf8.size()));
    appendLe16(cdBuf, 0); // Extra length
    appendLe16(cdBuf, 0); // Comment length
    appendLe16(cdBuf, 0); // Disk number start
    appendLe16(cdBuf, 0); // Internal attrs
    appendLe32(cdBuf, 0); // External attrs
    appendLe32(cdBuf, rec.localHeaderOffset);
    cdBuf.append(rec.nameUtf8);
  }
  QByteArray eocd;
  appendLe32(eocd, 0x06054b50u); // End of central directory
  appendLe16(eocd, 0);           // Disk number
  appendLe16(eocd, 0);           // CD start disk
  appendLe16(eocd, quint16(central.size()));
  appendLe16(eocd, quint16(central.size()));
  appendLe32(eocd, quint32(cdBuf.size()));
  appendLe32(eocd, cdOffset);
  appendLe16(eocd, 0); // Comment length

  if (out.write(cdBuf) != cdBuf.size() || out.write(eocd) != eocd.size() ||
      !out.commit()) {
    if (errorOut)
      *errorOut = QStringLiteral("Could not finalize diagnostic archive.");
    return false;
  }
  return true;
}

void exportZip(const QString &zipPath, const QList<Model::Machine> &machines,
               const QString &selectedMachineId) {
  QList<ZipEntry> entries;

  QStringList sysLines;
  sysLines << QStringLiteral("ClassicMac Diagnostics Bundle");
  sysLines << QStringLiteral("Generated (UTC): ") +
                  QDateTime::currentDateTimeUtc().toString(Qt::ISODate);
  sysLines << QStringLiteral("ClassicMac Version: ") +
                  QStringLiteral(CLASSICMAC_VERSION);
  sysLines << QStringLiteral("Qt Runtime Version: ") +
                  QString::fromLatin1(qVersion());
  sysLines << QStringLiteral("Host OS: ") + QSysInfo::prettyProductName();
  sysLines << QStringLiteral("Kernel: ") + QSysInfo::kernelType() +
                  QLatin1Char(' ') + QSysInfo::kernelVersion();
  sysLines << QStringLiteral("CPU Architecture: ") +
                  QSysInfo::currentCpuArchitecture();
  if (qApp) {
    sysLines << QStringLiteral("Qt Platform Plugin: ") +
                    QGuiApplication::platformName();
  }
  sysLines << QStringLiteral("Machines in Library: ") +
                  QString::number(machines.size());
  if (!selectedMachineId.isEmpty())
    sysLines << QStringLiteral("Selected Machine ID: ") + selectedMachineId;
  QDir binDir(Model::runtime() + QStringLiteral("/bin"));
  if (binDir.exists()) {
    const QStringList bins =
        binDir.entryList(QDir::Files | QDir::Executable, QDir::Name);
    sysLines << QStringLiteral("Bundled Binaries: ") + bins.join(QStringLiteral(", "));
  }
  entries.append({QStringLiteral("system-info.txt"),
                  sanitizeText(sysLines.join('\n') + QLatin1Char('\n')).toUtf8()});

  for (int i = 0; i < machines.size(); ++i) {
    const auto &m = machines[i];
    const QString cleanMachineName = sanitizeText(m.name());
    const QString prefix =
        QStringLiteral("machines/%1-%2/")
            .arg(i + 1)
            .arg(safeArchiveSlug(cleanMachineName, i));
    const QJsonObject cleanCfg = sanitizeConfig(m.config);
    entries.append({prefix + QStringLiteral("config.json"),
                    QJsonDocument(cleanCfg).toJson(QJsonDocument::Indented)});

    for (const QString &logName :
         {QStringLiteral("qemu.log"), QStringLiteral("qemu.log.1"),
          QStringLiteral("qemu.log.2")}) {
      const QString logPath = m.folder + QLatin1Char('/') + logName;
      if (QFileInfo(logPath).isFile()) {
        const QByteArray raw = readLogTail(logPath, kMaxSessionLogBytes);
        const QString clean = sanitizeText(QString::fromUtf8(raw));
        entries.append({prefix + logName, clean.toUtf8()});
      }
    }
    const QString statePath = m.folder + QStringLiteral("/.session-state.json");
    if (QFileInfo(statePath).isFile()) {
      const QByteArray raw = readLogTail(statePath, 65536);
      entries.append({prefix + QStringLiteral("session-state.json"),
                      sanitizeText(QString::fromUtf8(raw)).toUtf8()});
    }
  }

  QString err;
  if (!writeZip(zipPath, entries, &err))
    Model::fail(err.isEmpty() ? QStringLiteral("Failed to write diagnostics zip.")
                              : err);
}

} // namespace Diagnostics
