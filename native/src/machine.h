#pragma once
#include <QtCore>
#include <stdexcept>
namespace Model {
[[noreturn]] inline void fail(const QString &s) {
  throw std::runtime_error(s.toUtf8().constData());
}
struct Machine {
  QString folder;
  QJsonObject config;
  QString id() const { return config["id"].toString(); }
  QString name() const { return config["name"].toString(); }
  QString family() const { return config["machineFamily"].toString(); }
};
struct RetroROM {
  QString label, file;
  qint64 bytes = 0;
  QByteArray digest;
  QString path() const;
  bool installed() const;
};
RetroROM retroROM(const QJsonObject &config);
bool retroProfile(const QString &family);
QString sharedVolumeName(const QString &path, const QString &overrideName = {});
QString runtime();
QString dataDirectory();
QString libraryFile();
QString documents();
QJsonObject readJSON(const QString &, qint64 max = 65536);
void writeJSON(const QString &, const QJsonValue &);
QString localName(QJsonValue, QString fallback = {});
QString machineFile(const QString &, const QString &);
QJsonObject validate(QJsonObject);
QJsonObject freshConfig(QString name, QString family = "powerMacG4");
Machine readMachine(const QString &);
QString uniqueFolder(const QString &parent, const QString &name);
Machine createMachine(QString name, QString family, int size,
                      const QString &parent, const QString &cd = {});
Machine duplicateMachine(const Machine &source, const QString &newName,
                         const QString &parent = {});
void growMachineDisk(Machine &machine, int newSizeGB);
QString qemuImgBinary();
QString binary(const QString &name);
QString pippinROMPath();
QString resolvePippinROM(const Machine &m);
QString g5GraphicsROMPath(const QString &card);
QString resolveG5GraphicsROM(const Machine &m,
                             const QString &cardOverride = {});
inline constexpr int kMaxExtraDisks = 4;
struct OpticalDrive {
  QString devicePath;
  QString label;
  QString volumeName;
  bool hasMedia = false;
};
QList<OpticalDrive> detectHostOpticalDrives();
bool isHostOpticalPath(const QString &path);
bool supportsExtraDisks(const QString &family);
bool supportsHostSharing();
QString sanitizedName(const QString &raw);
QProcessEnvironment hostEnvironment();
struct PrintPorts {
  quint16 lpd = 0;
  quint16 ipp = 0;
  quint16 raw = 0;
  QString bridgePath;
  bool active() const {
    return lpd > 0 && ipp > 0 && raw > 0 && !bridgePath.isEmpty();
  }
};
struct WebProxyPorts {
  quint16 port = 0;
  QString bridgePath;
  bool active() const { return port > 0 && !bridgePath.isEmpty(); }
};
QStringList qemuArguments(const Machine &m, int vncPort,
                          const QString &audioOverride = {},
                          const PrintPorts &printPorts = {},
                          const WebProxyPorts &webProxyPorts = {});
QStringList argumentsFor(const Machine &, int port, bool silent = false);
bool supportedVersion(const QString &);
bool makeSparse(QFile &);
bool isOSXFamily(const QString &family);
bool supportsG5OS(const QString &osVersion);
bool validateOsxNvram(const QByteArray &data, QString *errorOut = nullptr);
QString osxRtcBase(const QString &nvramPath, qint64 nowUtcSeconds = -1);
} // namespace Model
