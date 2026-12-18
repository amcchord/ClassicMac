#include "machine.h"
#include <QDirIterator>
#include <QStandardPaths>
#include <QTimeZone>
#include <algorithm>
#include <zlib.h>
#ifdef Q_OS_WIN
#include <io.h>
#include <windows.h>
#include <winioctl.h>
#elif defined(Q_OS_LINUX)
#include <fcntl.h>
#include <linux/cdrom.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>
#ifndef FICLONE
#define FICLONE _IOW(0x94, 9, int)
#endif
#elif defined(Q_OS_MACOS)
#include <sys/clonefile.h>
#include <sys/stat.h>
#endif
namespace Model {
QString runtime() {
  auto r = qEnvironmentVariable("CLASSICMAC_RUNTIME");
  return r.isEmpty() ? QCoreApplication::applicationDirPath() + "/runtime"
                     : QDir(r).absolutePath();
}
QString dataDirectory() {
  auto r = qEnvironmentVariable("CLASSICMAC_TEST_HOME");
  if (r.isEmpty()) {
#ifdef Q_OS_WIN
    r = qEnvironmentVariable("APPDATA") + "/classicmac-desktop";
#else
    r = QStandardPaths::writableLocation(
            QStandardPaths::GenericConfigLocation) +
        "/classicmac-desktop";
#endif
  }
  QDir().mkpath(r);
  return r;
}
QString libraryFile() { return dataDirectory() + "/library.json"; }
QString documents() {
  auto p = qEnvironmentVariable("CLASSICMAC_TEST_DOCUMENTS");
  if (p.isEmpty())
    p = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation) +
        "/ClassicMac";
  if (!QDir().mkpath(p))
    fail("Cannot create the ClassicMac documents folder.");
  return p;
}
QJsonObject readJSON(const QString &path, qint64 max) {
  QFile f(path);
  if (!f.open(QFile::ReadOnly) || f.size() > max)
    fail("Cannot read " + QFileInfo(path).fileName() + ".");
  QJsonParseError e;
  auto d = QJsonDocument::fromJson(f.readAll(), &e);
  if (e.error != QJsonParseError::NoError || !d.isObject())
    fail("Invalid machine JSON.");
  return d.object();
}
void writeJSON(const QString &path, const QJsonValue &value) {
  QSaveFile f(path);
  if (!f.open(QFile::WriteOnly))
    fail("Cannot save " + QFileInfo(path).fileName() + ".");
  auto data = value.isArray() ? QJsonDocument(value.toArray()).toJson()
                              : QJsonDocument(value.toObject()).toJson();
  if (f.write(data) != data.size() || !f.commit())
    fail("The disk could not save the configuration.");
}
QString localName(QJsonValue v, QString fallback) {
  auto s = (v.isUndefined() || v.isNull()) ? fallback : v.toString();
  if (s.isEmpty() || s.size() > 100 || s == "." || s == ".." ||
      s.contains(QRegularExpression("[\\\\/:\\x00-\\x1f]")))
    fail("A machine file name must stay inside its .classic folder.");
  return s;
}
QString machineFile(const QString &folder, const QString &name) {
  QString root = QFileInfo(folder).canonicalFilePath();
  QFileInfo f(root + "/" + localName(name));
  if (root.isEmpty() || !f.isFile() || f.isSymLink() ||
      QFileInfo(f.canonicalFilePath()).absolutePath() != root)
    fail("Machine files must be regular files inside the .classic folder.");
  return f.canonicalFilePath();
}
static int integer(QJsonObject &c, const QString &key, int fallback, int low,
                   int high) {
  if (!c.contains(key))
    c[key] = fallback;
  auto v = c[key];
  double d = v.toDouble(-1);
  if (!v.isDouble() || d != int(d) || d < low || d > high)
    fail("Unsupported " + key + " setting.");
  return int(d);
}
QString sharedVolumeName(const QString &path, const QString &overrideName) {
  // Earlier versions persisted the fixed default for every folder.
  auto tag = overrideName.isEmpty() || overrideName == "Shared Files"
                 ? QFileInfo(QString(path).replace('\\', '/')).fileName()
                 : overrideName;
  tag.remove(':');
  tag.replace(',', '-');
  tag.remove(QRegularExpression("[\\x00-\\x1f]"));
  tag = tag.trimmed().left(27).trimmed();
  return tag.isEmpty() ? QStringLiteral("Shared Files") : tag;
}
bool retroProfile(const QString &family) {
  return family == "compact68k" || family == "oldworldPpc" || family == "windowsPC";
}
QString RetroROM::path() const { return dataDirectory() + "/ROMs/" + file; }
bool RetroROM::installed() const {
  QFile f(path());
  QFileInfo info(f);
  return bytes && !info.isSymLink() && info.isFile() && info.size() == bytes &&
         f.open(QFile::ReadOnly) &&
         QCryptographicHash::hash(f.read(bytes + 1), QCryptographicHash::Sha256).toHex() == digest;
}
RetroROM retroROM(const QJsonObject &config) {
  const auto family = config["machineFamily"].toString();
  if (family != "oldworldPpc" && family != "compact68k") return {};
  const QString model = family == "oldworldPpc" ? QStringLiteral("pmac7500")
                                                : config["compactModel"].toString();
  if (family == "compact68k" && model == "pmac7500") return {};
  static const QMap<QString, RetroROM> roms = {
      {"mac512k", {"Macintosh 512K", "mac-512k-v1.rom", 65536,
          "fe6a1ceff5b3eefe32f20efea967cdf8cd4cada291ede040600e7f6c9e2dfc0e"}},
      {"macplus", {"Macintosh Plus", "mac-plus-v3.rom", 131072,
          "dd908e2b65772a6b1f0c859c24e9a0d3dcde17b1c6a24f4abd8955846d7895e7"}},
      {"macse", {"Macintosh SE", "mac-se-fdhd-v1.rom", 262144,
          "bb0cb4786e2e004b701dda9bec475598bc82a4f27eb7b11e6b78dfcee1434f71"}},
      {"macclassic", {"Macintosh Classic", "mac-classic-v1.rom", 524288,
          "c1c47260bacac2473e21849925fbfdf48e5ab584aaef7c6d54569d0cb6b41cce"}},
      {"pmac7500", {"Power Macintosh 7500", "pmac-7500-v2.rom", 4194304,
          "098b588dbe12fdfa3d388636e431ccae69cd1c6e984801267b9b2602babbfd22"}},
  };
  return roms.value(model);
}
bool isOSXFamily(const QString &family) {
  return family == QLatin1String("powerMacOSX") ||
         family == QLatin1String("powerMacG5");
}
bool supportsG5OS(const QString &osVersion) {
  const QString raw = osVersion.trimmed();
  if (raw.isEmpty())
    return true;
  if (raw.startsWith("10.0") || raw.startsWith("10.1") ||
      raw.startsWith("10.2"))
    return false;
  if (raw.startsWith("10.3")) {
    const auto parts = raw.split('.');
    if (parts.size() >= 3) {
      bool ok = false;
      const int patch = parts[2].toInt(&ok);
      if (ok)
        return patch >= 4;
    }
    return false;
  }
  return raw.startsWith("10.4") || raw.startsWith("10.5");
}
QJsonObject validate(QJsonObject c) {
  if (!QRegularExpression("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$",
                          QRegularExpression::CaseInsensitiveOption)
           .match(c["id"].toString())
           .hasMatch())
    fail("Invalid machine identity.");
  if (!c.contains("machineFamily") || c["machineFamily"].isNull() ||
      (c["machineFamily"].isString() &&
       c["machineFamily"].toString().isEmpty()))
    c["machineFamily"] = c.contains("pramImageName")
                             ? QStringLiteral("quadra800")
                             : QStringLiteral("powerMacG4");
  auto family = c["machineFamily"].toString();
  if (!QStringList{"powerMacG4", "quadra800", "powerMac7500", "powerMacOSX",
                   "powerMacG5", "pippin", "oldworldPpc", "compact68k", "windowsPC"}
           .contains(family))
    fail("Unknown Mac model.");
  auto name = c["name"].toString().trimmed();
  if (name.isEmpty() || name.size() > 100 ||
      name.contains(QRegularExpression("[\\x00-\\x1f\\x7f]")))
    fail("Give your Mac a name of up to 100 characters.");
  c["name"] = name;
  bool quad = family == "quadra800", copland = family == "powerMac7500";
  bool osx = family == "powerMacOSX", g5 = family == "powerMacG5",
       anyOsx = osx || g5, pippin = family == "pippin";
  const int defaultRam = quad      ? 128
                         : copland ? 32
                         : g5      ? 2048
                         : osx     ? 1024
                         : pippin  ? 13
                                   : 512;
  const int minRam = family == "windowsPC" ? 16 : quad ? 16 : g5 ? 512 : osx ? 256 : pippin ? 5 : 32;
  const int maxRam = quad      ? 1000
                     : copland ? 32
                     : g5      ? 16384
                     : osx     ? 2048
                     : pippin  ? 16
                               : 896;
  int ram = integer(c, "ramMB", defaultRam, family == "compact68k" ? 4 : 5, 65536);
  c["ramMB"] = std::clamp(ram, minRam, maxRam);
  if (g5) {
    int cpus = integer(c, "cpuCount", 2, 1, 64);
    c["cpuCount"] = std::clamp(cpus, 1, 16);
  } else {
    c.remove("cpuCount");
  }
  int width = integer(c, "width", 1024, 480, 3840);
  int height = integer(c, "height", 768, family == "compact68k" ? 342 : 384, 2160);
  int depth = integer(c, "depth", 16, 1, 32);
  if (!QList<int>{1, 2, 4, 8, 16, 24, 32}.contains(depth))
    fail("Unsupported color depth.");
  c["diskImageName"] = localName(c["diskImageName"], "disk.img");
  c["pramImageName"] = localName(c["pramImageName"], "pram.img");
  if (pippin) {
    QString videoOut =
        c.contains("pippinVideoOut") && c["pippinVideoOut"].isString()
            ? c["pippinVideoOut"].toString()
            : QStringLiteral("ntsc");
    if (!QStringList{"ntsc", "pal", "vga"}.contains(videoOut))
      videoOut = QStringLiteral("ntsc");
    c["pippinVideoOut"] = videoOut;
    c["flashImageName"] = localName(c["flashImageName"], "flash.img");
    if (c.contains("pippinROMPath") && !c["pippinROMPath"].isNull()) {
      if (!c["pippinROMPath"].isString() ||
          c["pippinROMPath"].toString().contains(QChar(0)))
        fail("Invalid pippinROMPath option.");
      const QString trimmedRom = c["pippinROMPath"].toString().trimmed();
      if (trimmedRom.isEmpty())
        c.remove("pippinROMPath");
      else
        c["pippinROMPath"] = trimmedRom;
    }
    if (c.contains("pippinControls") && !c["pippinControls"].isNull() &&
        !c["pippinControls"].isObject())
      fail("Invalid pippinControls option.");
  }
  if (!c.contains("graphicsCard") || c["graphicsCard"].isNull())
    c["graphicsCard"] = "standard";
  if (!QStringList{"standard", "atiRadeon", "atiRadeon9800", "atiRadeon7000"}
           .contains(c["graphicsCard"].toString()))
    fail("Unknown graphics card.");
  if (family == "powerMacG4") {
    if (c["graphicsCard"].toString() != "atiRadeon")
      c["graphicsCard"] = "standard";
  } else if (g5) {
    if (!QStringList{"atiRadeon9800", "atiRadeon7000"}.contains(
            c["graphicsCard"].toString()))
      c["graphicsCard"] = "standard";
  } else {
    c["graphicsCard"] = "standard";
  }
  if (g5) {
    if (c.contains("g5GraphicsROMPath") && !c["g5GraphicsROMPath"].isNull()) {
      if (!c["g5GraphicsROMPath"].isString() ||
          c["g5GraphicsROMPath"].toString().contains(QChar(0)))
        fail("Invalid g5GraphicsROMPath option.");
      const QString trimmedRom = c["g5GraphicsROMPath"].toString().trimmed();
      if (trimmedRom.isEmpty())
        c.remove("g5GraphicsROMPath");
      else
        c["g5GraphicsROMPath"] = trimmedRom;
    }
    if (c["graphicsCard"].toString() == "atiRadeon9800") {
      QString glMode = c.contains("g5GraphicsGLMode") &&
                               c["g5GraphicsGLMode"].isString()
                           ? c["g5GraphicsGLMode"].toString()
                           : QStringLiteral("fast");
      if (!QStringList{"off", "on", "fast"}.contains(glMode))
        glMode = QStringLiteral("fast");
      c["g5GraphicsGLMode"] = glMode;
    } else {
      c.remove("g5GraphicsGLMode");
    }
  } else {
    c.remove("g5GraphicsROMPath");
    c.remove("g5GraphicsGLMode");
  }
  for (auto key : {"sound", "networking", "tabletInput", "classicInputHelpers",
                   "useG4CPU", "useEnhancedFramebuffer", "bootFromCD",
                   "bootFromFloppy", "toolsCDInserted", "useVirtioDisk",
                   "legacyMouseTracking", "printingEnabled", "retroWebProxy"}) {
    if (!c.contains(key))
      c[key] = !QStringList{"bootFromCD", "bootFromFloppy", "toolsCDInserted",
                            "useVirtioDisk", "printingEnabled", "retroWebProxy"}
                    .contains(key);
    if (!c[key].isBool())
      fail("Invalid " + QString(key) + " option.");
  }
  if (c.contains("printerName")) {
    if (c["printerName"].isNull()) {
      c.remove("printerName");
    } else {
      if (!c["printerName"].isString())
        fail("Invalid printerName option.");
      const QString rawPrinter = c["printerName"].toString();
      if (rawPrinter.size() > 256 ||
          rawPrinter.contains(QRegularExpression("[\\x00-\\x1f\\x7f]")))
        fail("Invalid printerName option.");
      const QString trimmed = rawPrinter.trimmed();
      if (trimmed.isEmpty())
        c.remove("printerName");
      else
        c["printerName"] = trimmed;
    }
  }
  if (copland || pippin) {
    c["networking"] = false;
    c["printingEnabled"] = false;
    c["retroWebProxy"] = false;
    c.remove("printerName");
    c.remove("networkMode");
    c.remove("networkInterface");
    c.remove("networkSubnetCIDR");
    c.remove("networkMACAddress");
    c.remove("networkNICModel");
    c.remove("networkPortForwards");
    c.remove("networkSocketMode");
    c.remove("networkSocketEndpoint");
  } else {
    if (c.contains("networkMode") && !c["networkMode"].isNull()) {
      if (!c["networkMode"].isString())
        fail("Invalid networkMode option.");
      const QString mode = c["networkMode"].toString().trimmed();
      if (mode.isEmpty() || mode == "user") {
        c.remove("networkMode");
      } else if (QStringList{"bridged", "shared", "host", "socket"}.contains(mode)) {
        c["networkMode"] = mode;
      } else {
        fail("Unsupported networkMode option.");
      }
    } else {
      c.remove("networkMode");
    }
    for (auto netStrKey : {"networkInterface", "networkSubnetCIDR", "networkSocketEndpoint"}) {
      if (c.contains(netStrKey)) {
        if (c[netStrKey].isNull()) {
          c.remove(netStrKey);
        } else {
          if (!c[netStrKey].isString() ||
              c[netStrKey].toString().contains(QRegularExpression("[\\x00-\\x1f\\x7f]")))
            fail(QString("Invalid %1 option.").arg(netStrKey));
          const QString trimmed = c[netStrKey].toString().trimmed();
          if (trimmed.isEmpty())
            c.remove(netStrKey);
          else
            c[netStrKey] = trimmed;
        }
      }
    }
    if (c.contains("networkMACAddress") && !c["networkMACAddress"].isNull()) {
      if (!c["networkMACAddress"].isString())
        fail("Invalid networkMACAddress option.");
      QString mac = c["networkMACAddress"].toString().trimmed().toLower();
      mac.replace('-', ':');
      if (mac.isEmpty()) {
        c.remove("networkMACAddress");
      } else {
        if (!QRegularExpression("^([0-9a-f]{2}:){5}[0-9a-f]{2}$").match(mac).hasMatch())
          fail("Invalid networkMACAddress format (expected aa:bb:cc:dd:ee:ff).");
        const int firstOctet = mac.left(2).toInt(nullptr, 16);
        if ((firstOctet & 0x01) != 0 || mac == "00:00:00:00:00:00" || mac == "ff:ff:ff:ff:ff:ff")
          fail("networkMACAddress must be a valid unicast Ethernet address.");
        if (quad && !mac.startsWith("08:00:07:"))
          fail("Quadra 800 requires Apple OUI prefix 08:00:07 for networkMACAddress.");
        c["networkMACAddress"] = mac;
      }
    } else {
      c.remove("networkMACAddress");
    }
    if (c.contains("networkNICModel") && !c["networkNICModel"].isNull()) {
      if (!c["networkNICModel"].isString())
        fail("Invalid networkNICModel option.");
      QString nic = c["networkNICModel"].toString().trimmed();
      if (nic.isEmpty() || nic == "auto") {
        c.remove("networkNICModel");
      } else if (!QStringList{"sungem", "rtl8139", "ne2k_pci", "pcnet", "e1000", "dp83932"}.contains(nic)) {
        fail("Unsupported networkNICModel option.");
      } else if (quad && nic != "dp83932") {
        c.remove("networkNICModel");
      } else {
        c["networkNICModel"] = nic;
      }
    } else {
      c.remove("networkNICModel");
    }
    if (c.contains("networkSocketMode") && !c["networkSocketMode"].isNull()) {
      if (!c["networkSocketMode"].isString())
        fail("Invalid networkSocketMode option.");
      const QString sm = c["networkSocketMode"].toString().trimmed();
      if (sm.isEmpty())
        c.remove("networkSocketMode");
      else if (QStringList{"mcast", "listen", "connect"}.contains(sm))
        c["networkSocketMode"] = sm;
      else
        fail("Unsupported networkSocketMode option.");
    } else {
      c.remove("networkSocketMode");
    }
    if (c.contains("networkPortForwards") && !c["networkPortForwards"].isNull()) {
      if (!c["networkPortForwards"].isArray())
        fail("Invalid networkPortForwards option.");
      QJsonArray cleanedForwards;
      const auto rawArr = c["networkPortForwards"].toArray();
      for (const auto &entry : rawArr) {
        if (!entry.isObject())
          fail("Invalid networkPortForwards entry.");
        const auto obj = entry.toObject();
        const QString proto = obj["protocol"].toString("tcp").toLower();
        if (proto != "tcp" && proto != "udp")
          fail("Port forward protocol must be tcp or udp.");
        const int hp = obj["hostPort"].toInt(-1);
        const int gp = obj["guestPort"].toInt(-1);
        if (hp < 1 || hp > 65535 || gp < 1 || gp > 65535)
          fail("Port forward ports must be between 1 and 65535.");
        QJsonObject cleanObj;
        cleanObj["protocol"] = proto;
        const QString ha = obj["hostAddress"].toString().trimmed();
        if (!ha.isEmpty())
          cleanObj["hostAddress"] = ha;
        cleanObj["hostPort"] = hp;
        cleanObj["guestPort"] = gp;
        const auto label = obj["label"].toString().trimmed().left(64);
        if (!label.isEmpty()) cleanObj["label"] = label;
        cleanedForwards.append(cleanObj);
      }
      if (cleanedForwards.isEmpty())
        c.remove("networkPortForwards");
      else
        c["networkPortForwards"] = cleanedForwards;
    } else {
      c.remove("networkPortForwards");
    }
  }
  int mouseDpi = integer(c, "mouseDPI", 0, 0, 100000);
  if (mouseDpi != 0 && mouseDpi < 100)
    fail("Unsupported mouseDPI setting.");
  if (c.contains("swapAltCommand") && !c["swapAltCommand"].isBool())
    fail("Invalid swapAltCommand option.");
  if (family != "powerMacG4")
    c["useVirtioDisk"] = false;
  if (family != "quadra800")
    c["useEnhancedFramebuffer"] = false;
  if (quad && !c["useEnhancedFramebuffer"].toBool()) {
    struct Mode {
      int w, h;
    };
    const Mode modes[] = {{640, 480}, {800, 600}, {1152, 870}};
    Mode best = modes[0];
    int bestDist = std::abs(width - best.w) + std::abs(height - best.h);
    for (const auto &mode : modes) {
      const int dist = std::abs(width - mode.w) + std::abs(height - mode.h);
      if (dist < bestDist) {
        best = mode;
        bestDist = dist;
      }
    }
    width = best.w;
    height = best.h;
    c["width"] = width;
    c["height"] = height;
    if (width == 1152) {
      if (depth > 8)
        depth = 8;
    } else if (depth == 16 || depth >= 24) {
      depth = 24;
    }
    c["depth"] = depth;
  }
  if (anyOsx) {
    c["depth"] = 32;
    c["classicInputHelpers"] = false;
    c["toolsCDInserted"] = false;
  }
  if (pippin) {
    const QString videoOut = c["pippinVideoOut"].toString("ntsc");
    c["width"] = 640;
    c["height"] = videoOut == "pal" ? 512 : 480;
    c["depth"] = 16;
    c["diskSizeGB"] = 0;
    c["graphicsCard"] = "standard";
    c["networking"] = false;
    c["printingEnabled"] = false;
    c["retroWebProxy"] = false;
    c.remove("printerName");
    c["tabletInput"] = false;
    c["classicInputHelpers"] = false;
    c["toolsCDInserted"] = false;
  }
  for (auto key : {"cdImagePath", "floppyImagePath", "sharedFolderPath"})
    if (c.contains(key) && !c[key].isNull() &&
        (!c[key].isString() || c[key].toString().contains(QChar(0))))
      fail("Invalid media path.");
  if (retroProfile(family)) {
    c["toolsCDInserted"] = false;
    c["networking"] = c["printingEnabled"] = c["retroWebProxy"] = false;
    c["classicInputHelpers"] = c["tabletInput"] = false;
    c["graphicsCard"] = "standard";
    if (family == "compact68k") {
      c["width"] = 512;
      c["height"] = 342;
      c["depth"] = 1;
      c["ramMB"] = 4;
    } else if (family == "oldworldPpc") {
      c["ramMB"] = std::clamp(ram, 64, 512);
    } else {
      c["ramMB"] = std::clamp(ram, 16, 128);
    }
  }
  if (osx || pippin || retroProfile(family))
    c.remove("sharedFolderPath");
  if (anyOsx || pippin)
    c.remove("floppyImagePath");
  if (pippin) {
    c["bootFromCD"] = !c["cdImagePath"].toString().trimmed().isEmpty();
  }
  if (!quad || c["floppyImagePath"].toString().isEmpty() ||
      c["bootFromCD"].toBool()) {
    c["bootFromFloppy"] = false;
  }
  if (c.contains("extraDiskPaths") && !c["extraDiskPaths"].isNull()) {
    if (!c["extraDiskPaths"].isArray())
      fail("Invalid extraDiskPaths option.");
    if (copland || pippin) {
      c.remove("extraDiskPaths");
    } else {
      const auto rawArr = c["extraDiskPaths"].toArray();
      if (rawArr.size() > kMaxExtraDisks)
        fail("At most 4 additional hard drives are supported.");
      const QString bootDiskName = c["diskImageName"].toString();
      QSet<QString> seenPaths;
      QJsonArray cleanedDisks;
      for (const auto &entry : rawArr) {
        if (!entry.isString())
          fail("Invalid extraDiskPaths entry.");
        const QString rawPath = entry.toString();
        if (rawPath.contains(QRegularExpression("[\\x00-\\x1f\\x7f]")))
          fail("Invalid additional hard drive path.");
        const QString trimmed = rawPath.trimmed();
        if (trimmed.isEmpty())
          fail("Additional hard drive path cannot be empty.");
        if (trimmed == bootDiskName)
          fail("The boot hard drive cannot be attached again as an additional drive.");
        QString norm = QDir::cleanPath(trimmed);
#ifdef Q_OS_WIN
        norm = norm.toLower();
#endif
        if (seenPaths.contains(norm))
          fail("Duplicate additional hard drive path.");
        seenPaths.insert(norm);
        cleanedDisks.append(trimmed);
      }
      if (cleanedDisks.isEmpty())
        c.remove("extraDiskPaths");
      else
        c["extraDiskPaths"] = cleanedDisks;
    }
  } else {
    c.remove("extraDiskPaths");
  }
  return c;
}
QJsonObject freshConfig(QString name, QString family) {
  return validate({{"id", QUuid::createUuid().toString(QUuid::WithoutBraces)},
                   {"name", name},
                   {"machineFamily", family},
                   {"diskSizeGB",
                    family == "quadra800" ? 2
                    : family == "pippin"  ? 0
                                          : 32}});
}
Machine readMachine(const QString &folder) {
  auto raw = readJSON(machineFile(folder, "config.json"));
  if (!raw.contains("machineFamily") || raw["machineFamily"].isNull() ||
      (raw["machineFamily"].isString() &&
       raw["machineFamily"].toString().isEmpty())) {
    const QString root = QFileInfo(folder).canonicalFilePath();
    const QString pramName =
        raw.contains("pramImageName") && raw["pramImageName"].isString()
            ? raw["pramImageName"].toString()
            : QStringLiteral("pram.img");
    const bool validPramName =
        !pramName.isEmpty() && pramName != "." && pramName != ".." &&
        !pramName.contains(QRegularExpression("[\\\\/:\\x00-\\x1f]"));
    const bool hasPram = !root.isEmpty() && validPramName &&
                         QFileInfo::exists(root + "/" + pramName);
    raw["machineFamily"] =
        hasPram ? QStringLiteral("quadra800") : QStringLiteral("powerMacG4");
  }
  auto c = validate(raw);
  if (c["machineFamily"].toString() == "pippin")
    machineFile(folder, c["flashImageName"].toString("flash.img"));
  else if (c["machineFamily"] == "compact68k") {
    machineFile(folder, "pram.img");
    if (QFileInfo::exists(folder + "/disk.img"))
      machineFile(folder, "disk.img");
    else if (!(c["compactModel"] == "macclassic" && c["romDisk"].toBool()))
      machineFile(folder, "floppy.img");
    if (QFileInfo::exists(folder + "/floppy2.img"))
      machineFile(folder, "floppy2.img");
  } else
    machineFile(folder, c["diskImageName"].toString());
  return {QFileInfo(folder).canonicalFilePath(), c};
}
QString uniqueFolder(const QString &parent, const QString &name) {
  QString base = name.trimmed();
  base.replace(QRegularExpression("[<>:\"/\\\\|?*\\x00-\\x1f]"), "-");
  base.remove(QRegularExpression("^[. ]+"));
  base.remove(QRegularExpression("[. ]+$"));
  base = base.left(100);
  if (base.isEmpty())
    base = "Mac OS";
  if (QRegularExpression("^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\\..*)?$",
                         QRegularExpression::CaseInsensitiveOption)
          .match(base)
          .hasMatch())
    base = "Mac " + base.left(96);
  QDir d(parent);
  if (!d.exists() && !d.mkpath("."))
    fail("Cannot create the machine destination.");
  for (int n = 1; n < 10000; ++n) {
    QString path = d.filePath(
        base + (n == 1 ? QString() : " " + QString::number(n)) + ".classic");
    if (QDir().mkdir(path))
      return path;
    if (!QFileInfo::exists(path))
      fail("Cannot create the machine folder.");
  }
  fail("Choose another machine name.");
}
bool makeSparse(QFile &f) {
#ifdef Q_OS_WIN
  DWORD returned = 0;
  return DeviceIoControl(reinterpret_cast<HANDLE>(_get_osfhandle(f.handle())),
                         FSCTL_SET_SPARSE, nullptr, 0, nullptr, 0, &returned,
                         nullptr);
#else
  Q_UNUSED(f);
  return true;
#endif
}
QString binary(const QString &name) {
  return runtime() + "/bin/" + name +
#ifdef Q_OS_WIN
         ".exe";
#else
         "";
#endif
}
QString qemuImgBinary() {
  const QString bundled = binary(QStringLiteral("qemu-img"));
  if (QFileInfo(bundled).isExecutable())
    return bundled;
  const QString sys = QStandardPaths::findExecutable(QStringLiteral("qemu-img"));
  if (!sys.isEmpty())
    return sys;
  return bundled;
}
namespace {
bool copyFileFastCloneOrSparse(const QString &srcPath, const QString &dstPath) {
  QFile::remove(dstPath);
#ifdef Q_OS_MACOS
  if (::clonefile(QFile::encodeName(srcPath).constData(),
                  QFile::encodeName(dstPath).constData(), 0) == 0) {
    QFile::setPermissions(dstPath, QFile::permissions(dstPath) |
                                       QFileDevice::ReadOwner |
                                       QFileDevice::WriteOwner |
                                       QFileDevice::ReadUser |
                                       QFileDevice::WriteUser);
    return true;
  }
  QFile::remove(dstPath);
#elif defined(Q_OS_LINUX)
  {
    const int srcFd = ::open(QFile::encodeName(srcPath).constData(), O_RDONLY);
    if (srcFd >= 0) {
      const int dstFd = ::open(QFile::encodeName(dstPath).constData(),
                               O_WRONLY | O_CREAT | O_EXCL, 0660);
      if (dstFd >= 0) {
        const int rc = ::ioctl(dstFd, FICLONE, srcFd);
        ::close(dstFd);
        ::close(srcFd);
        if (rc == 0) {
          QFile::setPermissions(dstPath, QFile::permissions(dstPath) |
                                             QFileDevice::ReadOwner |
                                             QFileDevice::WriteOwner |
                                             QFileDevice::ReadUser |
                                             QFileDevice::WriteUser);
          return true;
        }
        ::unlink(QFile::encodeName(dstPath).constData());
      } else {
        ::close(srcFd);
      }
    }
  }
#endif
  QFile src(srcPath);
  if (!src.open(QFile::ReadOnly))
    return false;
  const qint64 totalSize = src.size();
  QFile dst(dstPath);
  if (!dst.open(QFile::WriteOnly | QFile::NewOnly))
    return false;
  makeSparse(dst);
  constexpr qint64 kChunk = 1048576;
  QByteArray buf(int(kChunk), Qt::Uninitialized);
  qint64 offset = 0;
  while (offset < totalSize) {
    const qint64 want = std::min(kChunk, totalSize - offset);
    const qint64 got = src.read(buf.data(), want);
    if (got <= 0)
      return false;
    bool allZero = true;
    const char *p = buf.constData();
    for (qint64 i = 0; i < got; ++i) {
      if (p[i] != 0) {
        allZero = false;
        break;
      }
    }
    if (!allZero) {
      if (!dst.seek(offset) || dst.write(p, got) != got)
        return false;
    }
    offset += got;
  }
  if (!dst.resize(totalSize) || !dst.flush())
    return false;
  dst.close();
  QFile::setPermissions(dstPath, QFile::permissions(dstPath) |
                                     QFileDevice::ReadOwner |
                                     QFileDevice::WriteOwner |
                                     QFileDevice::ReadUser |
                                     QFileDevice::WriteUser);
  return true;
}
} // namespace
Machine duplicateMachine(const Machine &source, const QString &newName,
                         const QString &parent) {
  const QString cleanName = sanitizedName(newName);
  if (cleanName.isEmpty())
    fail("Enter a name for the duplicated Mac.");
  const QString srcRoot = QFileInfo(source.folder).canonicalFilePath();
  if (srcRoot.isEmpty() || !QFileInfo(srcRoot).isDir())
    fail("The source machine folder could not be found.");
  const QString destParent =
      parent.isEmpty() ? QFileInfo(srcRoot).absolutePath() : parent;
  const QString dstRoot = uniqueFolder(destParent, cleanName);
  bool complete = false;
  auto cleanup = qScopeGuard([&] {
    if (!complete)
      QDir(dstRoot).removeRecursively();
  });

  QDir srcDir(srcRoot);
  const auto entries = srcDir.entryInfoList(
      QDir::Files | QDir::NoDotAndDotDot | QDir::Hidden);
  for (const QFileInfo &info : entries) {
    const QString fn = info.fileName();
    if (info.isSymLink())
      continue;
    if (fn == QLatin1String("config.json") ||
        fn == QLatin1String(".session-state.json") ||
        fn.startsWith(QLatin1String("qemu.log")))
      continue;
    if (!copyFileFastCloneOrSparse(info.absoluteFilePath(),
                                   dstRoot + QLatin1Char('/') + fn)) {
      fail("Could not copy " + fn + " while duplicating the Mac.");
    }
  }

  QJsonObject next = source.config;
  next["id"] = QUuid::createUuid().toString(QUuid::WithoutBraces);
  next["name"] = cleanName;
  const QString dstCanon = QFileInfo(dstRoot).canonicalFilePath();
  const QString dstPrefix = dstCanon.isEmpty() ? dstRoot : dstCanon;
  for (auto key : {"cdImagePath", "floppyImagePath"}) {
    const QString path = next[key].toString();
    if (!path.isEmpty()) {
      const QString canon = QFileInfo(path).canonicalFilePath();
      if (!canon.isEmpty() && canon.startsWith(srcRoot + QLatin1Char('/'))) {
        const QString rel = canon.mid(srcRoot.size() + 1);
        if (QFileInfo(dstPrefix + QLatin1Char('/') + rel).isFile())
          next[key] = dstPrefix + QLatin1Char('/') + rel;
      }
    }
  }
  if (next.contains("extraDiskPaths") && next["extraDiskPaths"].isArray()) {
    QJsonArray remapped;
    for (const auto &entry : next["extraDiskPaths"].toArray()) {
      QString path = entry.toString();
      if (!path.isEmpty()) {
        const QString canon = QFileInfo(path).canonicalFilePath();
        if (!canon.isEmpty() && canon.startsWith(srcRoot + QLatin1Char('/'))) {
          const QString rel = canon.mid(srcRoot.size() + 1);
          if (QFileInfo(dstPrefix + QLatin1Char('/') + rel).isFile())
            path = dstPrefix + QLatin1Char('/') + rel;
        }
      }
      remapped.append(path);
    }
    next["extraDiskPaths"] = remapped;
  }
  next = validate(next);
  writeJSON(dstRoot + QStringLiteral("/config.json"), next);
  complete = true;
  return readMachine(dstRoot);
}
void growMachineDisk(Machine &machine, int newSizeGB) {
  const QString fam = machine.family();
  if (fam == QLatin1String("pippin") || fam == QLatin1String("powerMac7500"))
    fail("Disk expansion is not supported for this Mac model.");
  const int currentGB = machine.config["diskSizeGB"].toInt();
  if (newSizeGB <= currentGB || newSizeGB > 2048)
    fail(QString("New disk size must be larger than %1 GB (up to 2048 GB).")
             .arg(currentGB));
  const QString diskPath =
      machineFile(machine.folder, machine.config["diskImageName"].toString());
  const qint64 targetBytes = qint64(newSizeGB) * 1073741824LL;
  const qint64 currentFileBytes = QFileInfo(diskPath).size();
  if (targetBytes <= currentFileBytes)
    fail("The virtual disk file is already at or above the requested size.");
  const bool isQcow2 =
      diskPath.endsWith(QLatin1String(".qcow2"), Qt::CaseInsensitive);
  const QString qemuImg = qemuImgBinary();
  if (QFileInfo(qemuImg).isExecutable()) {
    QProcess proc;
    proc.setProgram(qemuImg);
    proc.setArguments({QStringLiteral("resize"), QStringLiteral("-f"),
                       isQcow2 ? QStringLiteral("qcow2") : QStringLiteral("raw"),
                       diskPath, QString::number(newSizeGB) + QLatin1Char('G')});
    proc.setProcessEnvironment(hostEnvironment());
    proc.start();
    if (!proc.waitForStarted(5000) || !proc.waitForFinished(60000) ||
        proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
      const QString err = QString::fromUtf8(proc.readAllStandardError()).trimmed();
      fail("Could not expand the virtual disk: " +
           (err.isEmpty() ? proc.errorString() : err));
    }
  } else {
    if (isQcow2)
      fail("qemu-img is required to expand a QCOW2 disk image.");
    QFile f(diskPath);
    if (!f.open(QIODevice::ReadWrite) || !f.resize(targetBytes))
      fail("Could not expand the virtual disk image.");
    f.close();
  }
  machine.config["diskSizeGB"] = newSizeGB;
  machine.config = validate(machine.config);
  writeJSON(machine.folder + QStringLiteral("/config.json"), machine.config);
}
Machine createMachine(QString name, QString family, int size,
                      const QString &parent, const QString &cd) {
  const bool pippin = family == "pippin";
  if (!QStringList{"powerMacG4", "quadra800", "powerMacOSX", "powerMacG5",
                   "pippin"}
           .contains(family) ||
      (!pippin && !QList<int>{1, 2, 4, 8, 16, 32, 64, 120}.contains(size)))
    fail("Choose a supported Mac model and disk capacity.");
  auto c = freshConfig(name, family);
  c["diskSizeGB"] = pippin ? 0 : size;
  QString folder = uniqueFolder(parent, name);
  bool complete = false;
  auto cleanup = qScopeGuard([&] {
    if (!complete)
      QDir(folder).removeRecursively();
  });
  if (pippin) {
    QFile flash(folder + "/" + c["flashImageName"].toString("flash.img"));
    if (!flash.open(QFile::WriteOnly | QFile::NewOnly))
      fail("Could not create Pippin Save Flash storage.");
    flash.write(QByteArray(131072, char(0xff)));
    flash.close();
    QFile nvram(folder + "/nvram.img");
    if (nvram.open(QFile::WriteOnly | QFile::NewOnly)) {
      nvram.write(QByteArray(8192, char(0x00)));
      nvram.close();
    }
    QFile pram(folder + "/pram.img");
    if (pram.open(QFile::WriteOnly | QFile::NewOnly)) {
      pram.write(QByteArray(256, char(0x00)));
      pram.close();
    }
  } else {
    QFile disk(folder + "/disk.img");
    if (!disk.open(QFile::WriteOnly | QFile::NewOnly) || !makeSparse(disk) ||
        !disk.resize(qint64(size) * 1073741824))
      fail("Could not create a sparse hard disk.");
    disk.close();
  }
  if (family == "powerMacG5") {
    QFile nvram(folder + "/nvram.img");
    if (!nvram.open(QFile::WriteOnly | QFile::NewOnly) ||
        nvram.write(QByteArray(16384, char(0xff))) != 16384)
      fail("Could not prepare Power Mac G5 startup memory.");
    nvram.close();
  }
  if (family == "quadra800") {
    const QString pram = folder + "/pram.img";
    if (!QFile::copy(runtime() + "/pram-seed.img", pram))
      fail("Could not prepare the Mac's parameter memory.");
    QFile::setPermissions(pram, QFile::permissions(pram) |
                                    QFileDevice::ReadOwner |
                                    QFileDevice::WriteOwner |
                                    QFileDevice::ReadUser |
                                    QFileDevice::WriteUser);
  }
  if (!cd.isEmpty()) {
    QString suffix = QFileInfo(cd).suffix().toLower();
    if (!QStringList{"iso", "img", "toast", "cdr", "dmg"}.contains(suffix) ||
        !QFileInfo(cd).isFile())
      fail("Choose an ISO, IMG, Toast, CDR or DMG image.");
    QString target = folder + "/Install CD." + suffix;
    if (!QFile::copy(cd, target))
      fail("Could not copy the installation CD.");
    QFile::setPermissions(target, QFile::permissions(target) |
                                      QFileDevice::ReadOwner |
                                      QFileDevice::WriteOwner |
                                      QFileDevice::ReadUser |
                                      QFileDevice::WriteUser);
    c["cdImagePath"] = target;
    c["bootFromCD"] = true;
  }
  writeJSON(folder + "/config.json", c);
  complete = true;
  return readMachine(folder);
}
bool supportedVersion(const QString &minimum) {
  auto a = QString(CLASSICMAC_VERSION).split('.'), b = minimum.split('.');
  for (int i = 0; i < 3; ++i) {
    int x = a.value(i).toInt(), y = b.value(i).toInt();
    if (x != y)
      return x > y;
  }
  return true;
}
bool supportsExtraDisks(const QString &family) {
  return !retroProfile(family) && family != QLatin1String("pippin") &&
         family != QLatin1String("powerMac7500");
}
bool isHostOpticalPath(const QString &path) {
  const QString trimmed = path.trimmed();
  if (trimmed.isEmpty() ||
      trimmed.contains(QRegularExpression("[\\x00-\\x1f\\x7f]")))
    return false;
#ifdef Q_OS_WIN
  return QRegularExpression("^(?:\\\\\\\\\\.\\\\|//\\./)[A-Za-z]:$")
      .match(trimmed)
      .hasMatch();
#else
  if (trimmed == QLatin1String("/dev/cdrom"))
    return true;
  return QRegularExpression(
             "^/dev/(?:sr[0-9]+|scd[0-9]+|cdrom[0-9]*|r?disk[0-9]+)$")
      .match(trimmed)
      .hasMatch();
#endif
}
QList<OpticalDrive> detectHostOpticalDrives() {
  QList<OpticalDrive> drives;
#ifdef Q_OS_WIN
  wchar_t driveBuf[512] = {0};
  const DWORD len = GetLogicalDriveStringsW(511, driveBuf);
  const UINT prevMode =
      SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
  for (const wchar_t *p = driveBuf; len > 0 && *p != L'\0';
       p += wcslen(p) + 1) {
    if (GetDriveTypeW(p) != DRIVE_CDROM)
      continue;
    const QChar letter = QChar(p[0]).toUpper();
    OpticalDrive drive;
    drive.devicePath = QStringLiteral("\\\\.\\%1:").arg(letter);
    wchar_t volBuf[MAX_PATH + 1] = {0};
    if (GetVolumeInformationW(p, volBuf, MAX_PATH + 1, nullptr, nullptr,
                              nullptr, nullptr, 0)) {
      drive.hasMedia = true;
      drive.volumeName = QString::fromWCharArray(volBuf).trimmed();
    }
    drive.label =
        drive.hasMedia && !drive.volumeName.isEmpty()
            ? QStringLiteral("%1: — %2").arg(letter, drive.volumeName)
            : QStringLiteral("%1: (CD/DVD Drive)").arg(letter);
    drives.append(drive);
  }
  SetErrorMode(prevMode);
#elif defined(Q_OS_LINUX)
  QMap<QString, QString> labelsByTarget;
  const QDir byLabelDir(QStringLiteral("/dev/disk/by-label"));
  if (byLabelDir.exists()) {
    for (const QFileInfo &info :
         byLabelDir.entryInfoList(QDir::Files | QDir::System)) {
      const QString target = info.canonicalFilePath();
      if (!target.isEmpty() && !labelsByTarget.contains(target)) {
        QString vol = info.fileName();
        vol.replace(QStringLiteral("\\x20"), QStringLiteral(" "));
        labelsByTarget.insert(target, vol);
      }
    }
  }
  QSet<QString> seenCanonical;
  QStringList candidates;
  for (int i = 0; i < 16; ++i)
    candidates << QStringLiteral("/dev/sr%1").arg(i);
  candidates << QStringLiteral("/dev/cdrom");
  for (const QString &cand : candidates) {
    const QByteArray native = QFile::encodeName(cand);
    struct stat st {};
    if (::stat(native.constData(), &st) != 0 || !S_ISBLK(st.st_mode))
      continue;
    const QString canon = QFileInfo(cand).canonicalFilePath();
    const QString dedupKey = canon.isEmpty() ? cand : canon;
    if (seenCanonical.contains(dedupKey))
      continue;
    seenCanonical.insert(dedupKey);

    OpticalDrive drive;
    drive.devicePath = cand;
    const QString blockName = QFileInfo(dedupKey).fileName();
    auto readSysText = [](const QString &sysPath) -> QString {
      QFile f(sysPath);
      if (!f.open(QFile::ReadOnly))
        return {};
      return QString::fromUtf8(f.readAll()).trimmed();
    };
    const QString vendor = readSysText(
        QStringLiteral("/sys/block/%1/device/vendor").arg(blockName));
    const QString model = readSysText(
        QStringLiteral("/sys/block/%1/device/model").arg(blockName));
    const QString hw = QStringList{vendor, model}
                           .join(' ')
                           .simplified();
    const int fd = ::open(native.constData(), O_RDONLY | O_NONBLOCK);
    if (fd >= 0) {
      drive.hasMedia =
          (::ioctl(fd, CDROM_DRIVE_STATUS, CDSL_CURRENT) == CDS_DISC_OK);
      ::close(fd);
    }
    drive.volumeName = labelsByTarget.value(dedupKey);
    if (drive.hasMedia && !drive.volumeName.isEmpty() && !hw.isEmpty())
      drive.label =
          QStringLiteral("%1 (%2 — %3)").arg(drive.volumeName, hw, cand);
    else if (drive.hasMedia && !drive.volumeName.isEmpty())
      drive.label = QStringLiteral("%1 (%2)").arg(drive.volumeName, cand);
    else if (!hw.isEmpty())
      drive.label = QStringLiteral("%1 (%2)").arg(hw, cand);
    else
      drive.label = QStringLiteral("Optical Drive (%1)").arg(cand);
    drives.append(drive);
  }
#elif defined(Q_OS_MACOS)
  const QByteArray cdPath("/dev/cdrom");
  struct stat st {};
  if (::stat(cdPath.constData(), &st) == 0 &&
      (S_ISCHR(st.st_mode) || S_ISBLK(st.st_mode))) {
    OpticalDrive drive;
    drive.devicePath = QStringLiteral("/dev/cdrom");
    drive.label = QStringLiteral("Optical Drive (/dev/cdrom)");
    drives.append(drive);
  }
#endif
  return drives;
}
bool supportsHostSharing() {
  return true;
}
QString sanitizedName(const QString &raw) {
  QString s = raw;
  s.remove(QRegularExpression("[\\x00-\\x1f\\x7f]"));
  return s.trimmed().left(100).trimmed();
}
QProcessEnvironment hostEnvironment() {
  QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
#ifdef Q_OS_WIN
  const QString appDir =
      QDir::toNativeSeparators(QCoreApplication::applicationDirPath());
  const QString currentPath = env.value("PATH");
  if (!appDir.isEmpty() &&
      !currentPath.split(';', Qt::SkipEmptyParts)
           .contains(appDir, Qt::CaseInsensitive))
    env.insert("PATH",
               currentPath.isEmpty() ? appDir : (appDir + ";" + currentPath));
#elif defined(Q_OS_LINUX)
  if (env.contains("CLASSICMAC_ORIG_LD_LIBRARY_PATH")) {
    const QString orig = env.value("CLASSICMAC_ORIG_LD_LIBRARY_PATH");
    if (orig.isEmpty())
      env.remove("LD_LIBRARY_PATH");
    else
      env.insert("LD_LIBRARY_PATH", orig);
  } else if (env.contains("APPDIR")) {
    const QString appDir = env.value("APPDIR");
    QStringList kept;
    for (const auto &entry :
         env.value("LD_LIBRARY_PATH").split(':', Qt::SkipEmptyParts))
      if (!entry.startsWith(appDir))
        kept << entry;
    if (kept.isEmpty())
      env.remove("LD_LIBRARY_PATH");
    else
      env.insert("LD_LIBRARY_PATH", kept.join(':'));
  }
  if (env.contains("CLASSICMAC_ORIG_QT_PLUGIN_PATH")) {
    const QString orig = env.value("CLASSICMAC_ORIG_QT_PLUGIN_PATH");
    if (orig.isEmpty())
      env.remove("QT_PLUGIN_PATH");
    else
      env.insert("QT_PLUGIN_PATH", orig);
  } else if (env.contains("APPDIR") ||
             env.value("QT_PLUGIN_PATH")
                 .startsWith(QCoreApplication::applicationDirPath())) {
    env.remove("QT_PLUGIN_PATH");
  }
  env.remove("CLASSICMAC_ORIG_LD_LIBRARY_PATH");
  env.remove("CLASSICMAC_ORIG_QT_PLUGIN_PATH");
#endif
  return env;
}
namespace {
constexpr int kOsxNvramBytes = 16384;
constexpr int kOsxBankBytes = 8192;

quint16 readBe16(const char *p) {
  return (quint16(quint8(p[0])) << 8) | quint16(quint8(p[1]));
}

quint32 readBe32(const char *p) {
  return (quint32(quint8(p[0])) << 24) | (quint32(quint8(p[1])) << 16) |
         (quint32(quint8(p[2])) << 8) | quint32(quint8(p[3]));
}

quint8 osxHeaderSum(const char *header16) {
  int total = 0;
  for (int i = 0; i < 16; ++i)
    total += (i == 1) ? 0 : int(quint8(header16[i]));
  while (total > 255)
    total = (total & 255) + (total >> 8);
  return quint8(total);
}

QList<QByteArray> validOsxBanks(const QByteArray &data) {
  QList<QByteArray> banks;
  if (data.size() != kOsxNvramBytes)
    return banks;
  for (int offset : {0, kOsxBankBytes}) {
    const QByteArray bank = data.mid(offset, kOsxBankBytes);
    const char *b = bank.constData();
    const quint32 computedAdler = static_cast<quint32>(::adler32(
        1L, reinterpret_cast<const Bytef *>(b + 20), kOsxBankBytes - 20));
    if (quint8(b[0]) == 0x5au && readBe16(b + 2) == 2 &&
        quint8(b[1]) == osxHeaderSum(b) && readBe32(b + 16) == computedAdler) {
      banks.append(bank);
    }
  }
  return banks;
}

int osxRtcOffset(const QByteArray &data) {
  QList<QByteArray> banks = validOsxBanks(data);
  if (banks.isEmpty())
    fail("This Mac's OS X startup memory is damaged. Restore a checkpoint or "
         "import the Mac again.");
  std::sort(banks.begin(), banks.end(),
            [](const QByteArray &a, const QByteArray &b) {
              return readBe32(a.constData() + 20) <
                     readBe32(b.constData() + 20);
            });
  if (banks.size() == 2) {
    const quint32 g0 = readBe32(banks[0].constData() + 20);
    const quint32 g1 = readBe32(banks[1].constData() + 20);
    if ((g0 == g1 && banks[0] != banks[1]) || (g1 - g0) >= 0x80000000u)
      fail("This Mac's startup-memory clock record is ambiguous.");
  }
  const QByteArray &bank = banks.last();
  const char *b = bank.constData();
  int offset = 0;
  QList<int> found;
  while (offset < kOsxBankBytes) {
    if (offset + 16 > kOsxBankBytes ||
        quint8(b[offset + 1]) != osxHeaderSum(b + offset))
      fail("This Mac's startup-memory partition record is damaged.");
    const int length = int(readBe16(b + offset + 2)) * 16;
    if (length < 16 || offset + length > kOsxBankBytes)
      fail("This Mac's startup-memory partition record is damaged.");
    QByteArray partName = bank.mid(offset + 4, 12);
    while (!partName.isEmpty() && partName.endsWith('\0'))
      partName.chop(1);
    if (partName == "APL,MacOS75") {
      if (length < 16 + 256)
        fail("This Mac's startup-memory clock record is incomplete.");
      const quint32 value = readBe32(b + offset + 16 + 0xec) & 0x00ffffffu;
      const int signedVal =
          (value & 0x800000u) ? int(value) - 0x1000000 : int(value);
      found.append(signedVal);
    }
    offset += length;
  }
  if (found.size() != 1 || found[0] < -86400 || found[0] > 86400)
    fail("This Mac's startup-memory clock record is not valid.");
  return found[0];
}
} // namespace

bool validateOsxNvram(const QByteArray &data, QString *errorOut) {
  if (!validOsxBanks(data).isEmpty())
    return true;
  if (errorOut)
    *errorOut = QStringLiteral(
        "This Mac's OS X startup memory is damaged. Restore a checkpoint or "
        "import the Mac again.");
  return false;
}

QString osxRtcBase(const QString &nvramPath, qint64 nowUtcSeconds) {
  const QFileInfo info(nvramPath);
  if (!info.exists() && !info.isSymLink())
    return QStringLiteral("base=utc");
  if (info.isSymLink() || !info.isFile())
    fail("This Mac's OS X startup memory could not be read.");
  QFile f(nvramPath);
  if (!f.open(QFile::ReadOnly) || f.size() != kOsxNvramBytes)
    fail("This Mac's OS X startup memory could not be read.");
  const QByteArray data = f.readAll();
  if (data.size() != kOsxNvramBytes)
    fail("This Mac's OS X startup memory could not be read.");
  const int offsetSec = osxRtcOffset(data);
  if (offsetSec == 0)
    return QStringLiteral("base=utc");
  const qint64 nowSec =
      nowUtcSeconds >= 0 ? nowUtcSeconds : QDateTime::currentSecsSinceEpoch();
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
  const QDateTime instant =
      QDateTime::fromSecsSinceEpoch(nowSec + offsetSec, QTimeZone::utc());
#else
  const QDateTime instant =
      QDateTime::fromSecsSinceEpoch(nowSec + offsetSec, Qt::UTC);
#endif
  return QStringLiteral("base=") +
         instant.toString(QStringLiteral("yyyy-MM-dd'T'HH:mm:ss"));
}

static QString g5RtcBase(const QString &nvramPath) {
  try {
    return osxRtcBase(nvramPath);
  } catch (...) {
    return QStringLiteral("base=utc");
  }
}

QStringList qemuArguments(const Machine &m, int port,
                          const QString &audioOverride,
                          const PrintPorts &printPorts,
                          const WebProxyPorts &webProxyPorts) {
  if (port < 5900 || port > 65535)
    fail("Invalid VNC display port.");
  auto c = validate(m.config);
  auto s = [&](const char *k) { return c[k].toString(); };
  auto b = [&](const char *k) { return c[k].toBool(); };
  auto opt = [](QString v) { return v.replace(",", ",,"); };
  auto r = runtime();
  if (m.family() == "powerMac7500")
    fail("Copland requires the macOS edition.");
  auto disk = m.family() == "pippin"
                  ? opt(m.folder + "/" + s("flashImageName"))
                  : opt(m.folder + "/" + s("diskImageName"));
#ifdef Q_OS_WIN
  QString audio = "dsound";
#elif defined(Q_OS_MACOS)
  QString audio = "coreaudio";
#else
  QString audio = "pa";
#endif
  if (!b("sound"))
    audio = "none";
  else if (!audioOverride.isEmpty()) {
    if (!QStringList{"none", "pa", "alsa", "dsound", "coreaudio", "pipewire",
                     "jack", "sdl"}
             .contains(audioOverride))
      fail("Unsupported audio backend.");
    audio = audioOverride;
  }
  const QString audioOpt =
      (audio == QLatin1String("dsound"))
          ? QStringLiteral("dsound,id=snd0,latency=50000")
          : (audio + QStringLiteral(",id=snd0"));
  QStringList extraDisks;
  if (supportsExtraDisks(m.family()) && c["extraDiskPaths"].isArray()) {
    const QString bootPath = m.folder + "/" + s("diskImageName");
    const QString bootCanon = QFileInfo(bootPath).canonicalFilePath();
    const QString bootClean = QDir::cleanPath(bootPath);
    for (const auto &entry : c["extraDiskPaths"].toArray()) {
      const QString p = entry.toString();
      const QString pCanon = QFileInfo(p).canonicalFilePath();
      const QString pClean = QDir::cleanPath(p);
#ifdef Q_OS_WIN
      const Qt::CaseSensitivity pathCase = Qt::CaseInsensitive;
#else
      const Qt::CaseSensitivity pathCase = Qt::CaseSensitive;
#endif
      if ((!bootCanon.isEmpty() && pCanon.compare(bootCanon, pathCase) == 0) ||
          pClean.compare(bootClean, pathCase) == 0)
        fail("The boot hard drive cannot be attached again as an additional drive.");
      extraDisks.append(p);
    }
  }
  auto diskFormat = [](const QString &path) -> QString {
    return path.trimmed().endsWith(QLatin1String(".qcow2"), Qt::CaseInsensitive)
               ? QStringLiteral("qcow2")
               : QStringLiteral("raw");
  };
  auto cdFormat = [](const QString &path) -> QString {
    if (!isHostOpticalPath(path))
      return QStringLiteral("raw");
#ifdef Q_OS_LINUX
    return QStringLiteral("host_cdrom");
#else
    return QStringLiteral("host_device");
#endif
  };
  auto fsdevPath = [&](const QString &path) -> QString {
#ifdef Q_OS_WIN
    return opt(QDir::fromNativeSeparators(path));
#else
    return opt(path);
#endif
  };
  bool ppc = m.family() == "powerMacG4",
       g5 = m.family() == "powerMacG5",
       cdBoot = b("bootFromCD") && !s("cdImagePath").isEmpty(),
       legacy = ppc && b("useVirtioDisk"),
       compatCD = cdBoot && (!b("useG4CPU") || legacy),
       ati = ppc && !cdBoot && s("graphicsCard") == "atiRadeon",
       tools = ppc && b("toolsCDInserted") && !cdBoot,
       sharing = !cdBoot && !s("sharedFolderPath").isEmpty(),
       hasVirtioExtraDisks =
           ppc && (legacy ? !extraDisks.isEmpty() : extraDisks.size() > 1),
       needsNdrvLoader =
           ppc && (tools || b("tabletInput") || ati || legacy || compatCD ||
                   sharing || hasVirtioExtraDisks);
  const QString customNIC = s("networkNICModel");
  const QString nicModel =
      (!ppc && !isOSXFamily(m.family()))
          ? QStringLiteral("dp83932")
          : ((!customNIC.isEmpty() && customNIC != "auto" && customNIC != "dp83932")
                 ? customNIC
                 : (legacy ? QStringLiteral("rtl8139") : QStringLiteral("sungem")));
  const QString netMode = s("networkMode").isEmpty() ? QStringLiteral("user") : s("networkMode");
  const QString macAddr = s("networkMACAddress");
  const QString macOpt = macAddr.isEmpty() ? QString() : QStringLiteral(",mac=") + macAddr;
  auto buildNicArg = [&]() -> QString {
    const bool netOn = b("networking");
    const bool slirp = !netOn || netMode == QLatin1String("user");
    if (!netOn) {
      if (!b("printingEnabled"))
        return QStringLiteral("none");
      QString nic = QStringLiteral("user,restrict=on,model=") + nicModel + macOpt;
      if (printPorts.active()) {
        const QString bridge = opt(printPorts.bridgePath);
        nic += QString(",guestfwd=tcp:10.0.2.4:515-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                   .arg(bridge)
                   .arg(printPorts.lpd);
        nic += QString(",guestfwd=tcp:10.0.2.4:631-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                   .arg(bridge)
                   .arg(printPorts.ipp);
        nic += QString(",guestfwd=tcp:10.0.2.4:9100-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                   .arg(bridge)
                   .arg(printPorts.raw);
      }
      return nic;
    }
    if (netMode == QLatin1String("socket")) {
#ifdef Q_OS_WIN
      const QString defaultSockMode = QStringLiteral("listen");
#else
      const QString defaultSockMode = QStringLiteral("mcast");
#endif
      const QString sockMode = s("networkSocketMode").isEmpty() ? defaultSockMode : s("networkSocketMode");
      const QString endpoint = s("networkSocketEndpoint").isEmpty()
                                   ? (sockMode == QLatin1String("mcast") ? QStringLiteral("230.0.0.1:1234")
                                                                         : QStringLiteral("127.0.0.1:4444"))
                                   : s("networkSocketEndpoint");
      return QStringLiteral("socket,model=") + nicModel + macOpt + QStringLiteral(",") + sockMode + QStringLiteral("=") + opt(endpoint);
    }
    if (netMode == QLatin1String("bridged") && !s("networkInterface").isEmpty()) {
#ifdef Q_OS_WIN
      return QStringLiteral("tap,model=") + nicModel + QStringLiteral(",ifname=") + opt(s("networkInterface")) + macOpt;
#else
      return QStringLiteral("bridge,model=") + nicModel + QStringLiteral(",br=") + opt(s("networkInterface")) + macOpt;
#endif
    }
    QString nic = QStringLiteral("user,model=") + nicModel + macOpt;
    if (c["networkPortForwards"].isArray()) {
      for (const auto &entry : c["networkPortForwards"].toArray()) {
        const auto obj = entry.toObject();
        const QString proto = obj["protocol"].toString("tcp").toLower();
        const QString host = obj["hostAddress"].toString().trimmed().isEmpty()
                                 ? QStringLiteral("127.0.0.1")
                                 : obj["hostAddress"].toString().trimmed();
        nic += QString(",hostfwd=%1:%2:%3-:%4")
                   .arg(proto, host)
                   .arg(obj["hostPort"].toInt())
                   .arg(obj["guestPort"].toInt());
      }
    }
    if (b("printingEnabled") && slirp && printPorts.active()) {
      const QString bridge = opt(printPorts.bridgePath);
      nic += QString(",guestfwd=tcp:10.0.2.4:515-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                 .arg(bridge)
                 .arg(printPorts.lpd);
      nic += QString(",guestfwd=tcp:10.0.2.4:631-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                 .arg(bridge)
                 .arg(printPorts.ipp);
      nic += QString(",guestfwd=tcp:10.0.2.4:9100-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                 .arg(bridge)
                 .arg(printPorts.raw);
    }
    if (b("retroWebProxy") && slirp && webProxyPorts.active()) {
      const QString bridge = opt(webProxyPorts.bridgePath);
      nic += QString(",guestfwd=tcp:10.0.2.5:8080-cmd:%1 --tcp-bridge 127.0.0.1 %2")
                 .arg(bridge)
                 .arg(webProxyPorts.port);
    }
    return nic;
  };
  QStringList a = {"-L",
                   r + (g5                          ? "/qemu-g5"
                        : m.family() == "powerMacOSX" ? "/qemu-osx"
                                                      : "/qemu/pc-bios"),
                   "-name",
                   opt(m.name()),
                   "-m",
                   QString::number(c["ramMB"].toInt()),
                   "-audiodev",
                   audioOpt,
                   "-display",
                   "vnc=127.0.0.1:" + QString::number(port - 5900) +
                       ",password=on,share=force-shared",
                   "-qmp",
                   "stdio",
                   "-monitor",
                   "none",
                   "-serial",
                   "none",
                   "-action",
                   "reboot=shutdown"};
  if (retroProfile(m.family())) {
    a << "-rtc" << "base=localtime";
    if (m.family() == "windowsPC") {
      const QString guest = s("guestOS");
      const bool w98 = guest == "win98";
      if (!w98 && guest != "win95" && guest != "win311")
        fail("Invalid Windows profile.");
      a << "-M" << (w98 ? "pc,acpi=on,vmport=off" : "pc,acpi=off")
        << "-cpu" << (w98 ? "pentium2" : guest == "win95" ? "pentium" : "486")
        << "-accel" << "tcg" << "-vga" << "std" << "-global" << "VGA.vgamem_mb=32"
        << "-nic" << "none" << "-drive" << "file=" + disk + ",format=raw,if=ide,index=0,media=disk"
        << "-device" << (w98 ? "ES1370,audiodev=snd0,addr=0x4" : "sb16,audiodev=snd0");
      if (w98) a << "-global" << "PIIX4_PM.disable_s3=1";
      return a;
    }
    const auto rom = retroROM(c);
    if (!rom.bytes) fail("Invalid Macintosh ROM profile.");
    a << "-bios" << rom.path();
    const auto pram = opt(m.folder + "/pram.img");
    if (m.family() == "oldworldPpc") {
      a << "-M" << "pmac7500,audiodev=snd0" << "-accel" << "tcg,tb-size=256"
        << "-drive" << "file=" + opt(m.folder + "/nvram.img") + ",if=mtd,index=0,format=raw"
        << "-drive" << "file=" + pram + ",if=mtd,index=1,format=raw"
        << "-drive" << "file=" + disk + ",if=none,id=hd0,format=raw"
        << "-device" << "scsi-hd,bus=mesh-scsi.0,scsi-id=0,drive=hd0"
        << "-drive" << "if=none,id=cd0,media=cdrom,readonly=on"
        << "-device" << "scsi-cd,bus=mesh-scsi.0,scsi-id=3,drive=cd0,vendor=SONY    ,product=CD-ROM CDU-8003A,ver=1.9a,quirk_mode_page_apple_vendor=on,quirk_mode_sense_rom_use_dbd=on,quirk_mode_page_vendor_specific_apple=on,quirk_mode_page_truncated=on";
    } else {
      const auto model = s("compactModel");
      const bool romBoot = model == "macclassic" && b("romDisk");
      const int shift = model == "mac512k" ? 10 : model == "macplus" ? 8 : romBoot ? 9 : 6;
      a[a.indexOf("-m") + 1] = model == "mac512k" ? "512K" : "4";
      a << "-M" << model + (romBoot ? ",rom-disk=on" : "") + ",audiodev=snd0"
        << "-accel" << "tcg,tb-size=64,thread=single" << "-icount" << QString("shift=%1,align=on").arg(shift)
        << "-drive" << "file=" + pram + ",if=mtd,format=raw";
      for (int i = 0; i < 2; ++i) {
        const QString file = m.folder + (i ? "/floppy2.img" : "/floppy.img");
        if (QFileInfo::exists(file))
          a << "-drive" << "file=" + opt(file) + QString(",if=floppy,index=%1,format=raw").arg(i);
      }
      if (QFileInfo::exists(m.folder + "/disk.img"))
        a << "-drive" << "file=" + opt(m.folder + "/disk.img") + ",if=none,id=hd0,format=raw"
          << "-device" << "scsi-hd,scsi-id=0,drive=hd0";
    }
    return a;
  }
  if (m.family() == "pippin") {
    const QString videoOut =
        c["pippinVideoOut"].toString(QStringLiteral("ntsc"));
    QString romPath = resolvePippinROM(m);
    if (romPath.isEmpty())
      romPath = m.folder + "/pippin.rom";
    const QString nvramPath = opt(m.folder + "/nvram.img");
    const QString pramPath = opt(m.folder + "/pram.img");
    a << "-accel" << "tcg,tb-size=512"
      << "-M" << QString("pippin,video-out=%1,audiodev=snd0").arg(videoOut)
      << "-bios" << romPath << "-rtc" << "base=localtime" << "-drive"
      << "file=" + disk + ",if=pflash,format=raw" << "-drive"
      << "file=" + nvramPath + ",if=mtd,index=0,format=raw" << "-drive"
      << "file=" + pramPath + ",if=mtd,index=1,format=raw";
    if (!s("cdImagePath").isEmpty())
      a << "-drive"
        << "file=" + opt(s("cdImagePath")) +
               ",if=none,id=cd0,media=cdrom,readonly=on,format=" +
               cdFormat(s("cdImagePath"));
    else
      a << "-drive" << "if=none,id=cd0,media=cdrom,readonly=on";
    a << "-device"
      << "scsi-cd,bus=mesh-scsi.0,scsi-id=3,drive=cd0,"
         "vendor=SONY    ,product=CD-ROM CDU-8003A,ver=1.9a,"
         "quirk_mode_page_apple_vendor=on,"
         "quirk_mode_sense_rom_use_dbd=on,"
         "quirk_mode_page_vendor_specific_apple=on,"
         "quirk_mode_page_truncated=on";
    return a;
  }
  if (m.family() == "powerMacOSX") {
    const auto width = c["width"].toInt() / 8 * 8;
    const auto height = c["height"].toInt();
    const auto flash = opt(m.folder + "/nvram.img");
    QString cd = "if=ide,index=2,media=cdrom,id=cd0,readonly=on";
    if (!s("cdImagePath").isEmpty())
      cd += ",file=" + opt(s("cdImagePath")) + ",format=" +
            cdFormat(s("cdImagePath"));
    QString osVersion;
    const QString tplPath = m.folder + "/template-info.json";
    if (QFileInfo::exists(tplPath)) {
      try {
        osVersion = readJSON(tplPath).value("osVersion").toString();
      } catch (...) {
      }
    }
    a << "-accel" << "tcg,tb-size=512"
      << "-M" << "mac99,via=pmu,usb=off,audiodev=snd0" << "-cpu" << "7400"
      << "-bios" << r + "/qemu-osx/openbios-ppc-osx"
      << "-global" << "macio-nvram.osx-flash=on"
      << "-drive" << "if=none,id=osxnv,file=" + flash + ",format=raw"
      << "-global" << "macio-nvram.drive=osxnv"
      << "-rtc" << osxRtcBase(m.folder + "/nvram.img")
      << "-drive" << "file=" + disk + ",format=raw,media=disk,index=0"
      << "-drive" << cd << "-boot" << (cdBoot ? "d" : "c")
      << "-vga" << "std" << "-global" << "VGA.host-resize=on"
      << "-global" << "VGA.romfile="
      << "-global" << "VGA.vgamem_mb=64"
      << "-global" << QString("VGA.xres=%1").arg(width)
      << "-global" << QString("VGA.yres=%1").arg(height)
      << "-g" << QString("%1x%2x32").arg(width).arg(height)
      << "-prom-env" << "output-device=ttya";
    if (!cdBoot) {
      a << "-global" << "screamer.osx-codec=on"
        << "-global" << "screamer.dma-lead-us=0";
      if (!osVersion.trimmed().startsWith(QStringLiteral("10.2")))
        a << "-global" << "via-pmu.osx-sleep=on";
    }
    const QString trimmedVer = osVersion.trimmed();
    const bool tabletInset = trimmedVer.startsWith(QStringLiteral("10.4")) ||
                             trimmedVer.startsWith(QStringLiteral("10.5"));
    a << "-device" << "pci-ohci,id=osx-usb"
      << "-device" << "usb-kbd,bus=osx-usb.0"
      << "-device"
      << (b("tabletInput")
              ? (tabletInset ? "usb-tablet,bus=osx-usb.0,macosx-compat=on"
                             : "usb-tablet,bus=osx-usb.0")
              : "usb-mouse,bus=osx-usb.0");
    if (extraDisks.size() >= 3)
      a << "-device" << "usb-hub,id=osx-hub,bus=osx-usb.0";
    for (int i = 0; i < extraDisks.size() && i < kMaxExtraDisks; ++i) {
      const QString escapedExtra = opt(extraDisks[i]);
      const QString fmt = diskFormat(extraDisks[i]);
      if (i == 0) {
        a << "-drive"
          << QString("file=%1,format=%2,media=disk,index=1").arg(escapedExtra, fmt);
      } else if (i == 1) {
        a << "-drive"
          << QString("file=%1,format=%2,media=disk,index=3").arg(escapedExtra, fmt);
      } else if (i == 2) {
        a << "-drive"
          << QString("file=%1,format=%2,if=none,id=extra2").arg(escapedExtra, fmt)
          << "-device"
          << (extraDisks.size() >= 3
                  ? "usb-storage,bus=osx-usb.0,port=3.1,drive=extra2"
                  : "usb-storage,bus=osx-usb.0,drive=extra2");
      } else if (i == 3) {
        a << "-drive"
          << QString("file=%1,format=%2,if=none,id=extra3").arg(escapedExtra, fmt)
          << "-device" << "usb-storage,bus=osx-usb.0,port=3.2,drive=extra3";
      }
    }
    a << "-nic" << buildNicArg();
    return a;
  }
  if (g5) {
    const auto width = c["width"].toInt() / 8 * 8;
    const auto height = c["height"].toInt();
    const auto flash = opt(m.folder + "/nvram.img");
    QString cd = "if=ide,index=0,media=cdrom,id=cd0,readonly=on";
    if (!s("cdImagePath").isEmpty())
      cd += ",file=" + opt(s("cdImagePath")) + ",format=" +
            cdFormat(s("cdImagePath"));
    QString osVersion;
    const QString tplPath = m.folder + "/template-info.json";
    if (QFileInfo::exists(tplPath)) {
      try {
        osVersion = readJSON(tplPath).value("osVersion").toString();
      } catch (...) {
      }
    }
    const QString trimmedVer = osVersion.trimmed();
    const bool tabletInset = trimmedVer.startsWith(QStringLiteral("10.4")) ||
                             trimmedVer.startsWith(QStringLiteral("10.5"));
    a << "-accel" << "tcg,tb-size=512"
      << "-M" << "mac99,via=pmu"
      << "-cpu" << "970fx"
      << "-smp" << QString::number(c["cpuCount"].toInt(2))
      << "-bios" << r + "/qemu-g5/openbios-ppc64-g5"
      << "-global" << "macio-newworld.audiodev=snd0"
      << "-rtc" << g5RtcBase(m.folder + "/nvram.img")
      << "-drive" << "if=mtd,index=0,file=" + flash + ",format=raw"
      << "-drive" << "file=" + disk + ",format=raw,if=none,id=sata0"
      << "-device" << "ide-hd,bus=sata.0,drive=sata0"
      << "-drive" << cd
      << "-boot" << (cdBoot ? "d" : "c");
    for (int i = 0; i < extraDisks.size() && i < kMaxExtraDisks; ++i) {
      const QString escapedExtra = opt(extraDisks[i]);
      const QString fmt = diskFormat(extraDisks[i]);
      if (i == 0) {
        a << "-drive"
          << QString("file=%1,format=%2,if=none,id=sata1").arg(escapedExtra, fmt)
          << "-device" << "ide-hd,bus=sata.1,drive=sata1";
      } else if (i == 1) {
        a << "-drive"
          << QString("file=%1,format=%2,if=none,id=extra1").arg(escapedExtra, fmt)
          << "-device" << "ide-hd,bus=ide.2,unit=1,drive=extra1";
      } else {
        const QString id = QString("extra%1").arg(i);
        a << "-drive"
          << QString("file=%1,format=%2,if=none,id=%3").arg(escapedExtra, fmt, id)
          << "-device" << "usb-storage,bus=usb-bus.2,drive=" + id;
      }
    }
    const QString card =
        cdBoot ? QStringLiteral("standard") : s("graphicsCard");
    QString romPath = resolveG5GraphicsROM(m, card);
    if (romPath.isEmpty())
      romPath = s("g5GraphicsROMPath");
    if (card == "atiRadeon9800" && !romPath.isEmpty()) {
      a << "-vga" << "none" << "-device"
        << QString("ati-radeon9800,bus=pci.0,addr=0x10,gl=%1,romfile=%2")
               .arg(c["g5GraphicsGLMode"].toString(QStringLiteral("fast")),
                    opt(romPath));
    } else if (card == "atiRadeon7000" && !romPath.isEmpty()) {
      a << "-vga" << "none" << "-device"
        << QString("ati-vga,model=rv100,bus=pci.0,addr=0x10,agp=on,romfile=%1")
               .arg(opt(romPath));
    } else {
      a << "-vga" << "std" << "-global" << "VGA.host-resize=on"
        << "-global" << "VGA.vgamem_mb=64"
        << "-g" << QString("%1x%2x32").arg(width).arg(height);
    }
    a << "-prom-env" << "output-device=ttya";
    if (b("tabletInput"))
      a << "-device" << (tabletInset ? "usb-tablet,axis-inset=75" : "usb-tablet");
    if (sharing) {
      const auto tag = sharedVolumeName(s("sharedFolderPath"), s("sharedVolumeName"));
      a << "-fsdev"
        << "local,id=hostshare,path=" + fsdevPath(s("sharedFolderPath")) +
               ",security_model=none,macos_compat=on"
        << "-device"
        << "virtio-9p-pci,bus=pcix1,addr=0x2,fsdev=hostshare,mount_tag=" +
               opt(tag);
    }
    a << "-nic" << buildNicArg();
    return a;
  }
  if (ppc) {
    if (legacy)
      a << "-nodefaults" << "-global" << "cuda.idle-irq-ms=50";
    else {
      if (!ati)
        a << "-global" << "cuda.idle-irq-ms=50";
      a << "-device"
        << (b("classicInputHelpers")
                ? "usb-mouse,id=classicmac-game-mouse"
                : "usb-mouse,id=classicmac-game-mouse,wheel-per-report=1");
    }
    a << "-accel" << "tcg,tb-size=512" << "-M"
      << (legacy ? "mac99,via=cuda,usb=off,audiodev=snd0"
                 : "mac99,via=cuda,audiodev=snd0")
      << "-cpu" << (b("useG4CPU") ? "7400" : "g3") << "-rtc"
      << "base=localtime" << "-global"
      << QString("macio-ide.dma-completion-delay-ns=%1")
             .arg(cdBoot ? 1000000 : 0)
      << "-prom-env" << "output-device=ttya";
    if (!cdBoot && !legacy)
      a << "-global" << "macio-ide.pio-status-drain=on";
    if (legacy) {
      a << "-drive" << "file=" + disk + ",format=raw,if=none,id=startup0";
      if (!compatCD)
        a << "-device" << "virtio-blk-pci,drive=startup0,addr=0xf";
      if (!cdBoot)
        a << "-prom-env" << "boot-device=/pci@f2000000/scsi@f/disk:\\\\:tbxi";
    } else
      a << "-drive" << "file=" + disk + ",format=raw,media=disk";
    for (int i = 0; i < extraDisks.size() && i < kMaxExtraDisks; ++i) {
      const QString escapedExtra = opt(extraDisks[i]);
      const QString fmt = diskFormat(extraDisks[i]);
      if (!legacy && i == 0) {
        a << "-drive"
          << QString("file=%1,format=%2,media=disk,index=1").arg(escapedExtra, fmt);
      } else {
        const int slot = legacy ? (0x15 + i) : (0x15 + i - 1);
        const QString id = QString("extra%1").arg(i);
        a << "-drive"
          << QString("file=%1,format=%2,if=none,id=%3").arg(escapedExtra, fmt, id)
          << "-device"
          << QString("virtio-blk-pci,drive=%1,addr=0x%2")
                 .arg(id)
                 .arg(slot, 0, 16);
      }
    }
    if (ati) {
      a << "-device" << "classicmac-display-control";
      int w = std::clamp(c["width"].toInt() / 8 * 8, 640, 1920),
          h = std::clamp(c["height"].toInt(), 480, 1440);
      a << "-vga" << "none" << "-device"
        << QString("ati-vga,id=ati0,model=r100,vgamem_mb=32,romfile=,guest_"
                   "hwcursor=on,xres=%1,yres=%2,refresh_rate=60000")
               .arg(w)
               .arg(h)
        << "-g" << "640x480x32" << "-prom-env"
        << QString("classicmac-display=%1x%2").arg(w).arg(h) << "-prom-env"
        << QString("retroboot-display=%1x%2").arg(w).arg(h);
    } else {
      a << "-vga" << "std" << "-global" << "VGA.host-resize=on" << "-global"
        << "VGA.vgamem_mb=64" << "-global" << "VGA.packed-lowbpp=on"
        << "-global" << "VGA.untracked-vram=on";
      if (b("tabletInput"))
        a << "-global" << "VGA.hardware-cursor=on";
      a << "-g"
        << QString("%1x%2x%3")
               .arg(c["width"].toInt())
               .arg(c["height"].toInt())
               .arg(c["depth"].toInt() >= 24 ? 32 : 15);
      if (!cdBoot && !legacy)
        a << "-icount" << "shift=4,sleep=off" << "-global"
          << "VGA.classicmac-boot-handoff=on";
    }
    if (!legacy || !s("cdImagePath").isEmpty())
      a << "-drive"
        << QString("if=ide,index=%1,media=cdrom,id=cd0,readonly=on")
                   .arg(cdBoot ? 2 : 3) +
               (s("cdImagePath").isEmpty()
                    ? QString()
                    : ",file=" + opt(s("cdImagePath")) + ",format=" +
                          cdFormat(s("cdImagePath")));
    if (!legacy)
      a << "-drive"
        << QString("if=ide,index=%1,media=cdrom,id=tools0,readonly=on")
               .arg(cdBoot ? 3 : 2);
    if (tools)
      a << "-drive"
        << "if=none,id=classicmac-tools,file=" +
               opt(r + "/ClassicMacTools.iso") + ",format=raw,readonly=on"
        << "-device"
        << (legacy ? "virtio-blk-pci,drive=classicmac-tools,addr=0x10"
                   : "virtio-blk-pci,drive=classicmac-tools");
    if (needsNdrvLoader)
      a << "-device" << "loader,addr=0x4000000,file=" + opt(r + "/ndrvloader")
        << "-prom-env" << "boot-command=init-program go";
    const bool hasNic = nicModel == QLatin1String("sungem") && (b("networking") || b("printingEnabled"));
    if (b("tabletInput")) {
      QString tablet = "virtio-tablet-pci";
      // With ATI, Sungem and Tools present, automatic allocation puts the
      // tablet in slot 18, sharing Sungem's interrupt. Mac OS 9 then stalls
      // during startup. Slot 19 uses the quiet line on every desktop host,
      // shared with the display-control device, which has no PCI interrupt.
      // On legacy 8.5/8.6, skip slot 18 (rtl8139 IRQ 29) and pin to 0x14.
      if (legacy)
        tablet += ",addr=0x14";
      else if (ati && tools && hasNic)
        tablet += ",addr=0x13";
      a << "-device" << tablet;
    }
    if (compatCD) {
      a << "-drive"
        << "if=none,id=bootcd,file=" + opt(s("cdImagePath")) +
               ",format=" + cdFormat(s("cdImagePath")) + ",readonly=on"
        << "-device"
        << (legacy ? "virtio-blk-pci,drive=bootcd,addr=0xf"
                   : "virtio-blk-pci,drive=bootcd")
        << "-prom-env"
        << (legacy ? "boot-device=/pci@f2000000/scsi@f/disk:\\\\:tbxi"
                   : "boot-device=virtio0:\\\\:tbxi");
      if (legacy)
        a << "-device" << "virtio-blk-pci,drive=startup0,addr=0x10";
    } else if (cdBoot) {
      a << "-boot" << "d";
    } else if (legacy && !s("cdImagePath").isEmpty()) {
      a << "-drive"
        << "if=none,id=classicmac-cd,file=" + opt(s("cdImagePath")) +
               ",format=" + cdFormat(s("cdImagePath")) + ",readonly=on"
        << "-device" << "virtio-blk-pci,drive=classicmac-cd,addr=0x11";
    }
  } else {
    a << "-M"
      << QString("q800%1,audiodev=snd0")
             .arg(b("useEnhancedFramebuffer") ? ",fb=none" : "")
      << "-bios" << r + "/Quadra800.rom" << "-rtc" << "base=localtime"
      << "-drive"
      << "file=" + opt(m.folder + "/" + s("pramImageName")) +
             ",format=raw,if=mtd"
      << "-device" << "scsi-hd,scsi-id=0,drive=hd0" << "-drive"
      << "file=" + disk + ",format=raw,if=none,id=hd0";
    const int quadraScsiIDs[kMaxExtraDisks] = {1, 2, 5, 6};
    for (int i = 0; i < extraDisks.size() && i < kMaxExtraDisks; ++i) {
      const QString id = QString("extra%1").arg(i);
      a << "-device"
        << QString("scsi-hd,scsi-id=%1,drive=%2").arg(quadraScsiIDs[i]).arg(id)
        << "-drive"
        << QString("file=%1,media=disk,format=%2,if=none,id=%3")
               .arg(opt(extraDisks[i]), diskFormat(extraDisks[i]), id);
    }
    a << "-device"
      << "scsi-cd,scsi-id=3,drive=cd0" << "-drive"
      << "media=cdrom,if=none,id=cd0,readonly=on" +
             (s("cdImagePath").isEmpty()
                  ? QString()
                  : ",file=" + opt(s("cdImagePath")) + ",format=" +
                        cdFormat(s("cdImagePath")))
      << "-device" << "scsi-cd,scsi-id=4,drive=tools0" << "-drive"
      << "media=cdrom,if=none,id=tools0,readonly=on" +
             (b("toolsCDInserted")
                  ? ",file=" + opt(r + "/ClassicMacTools.iso") + ",format=raw"
                  : QString())
      << "-device" << "nubus-virtio-mmio,romfile=" + opt(r + "/declrom")
      << "-drive"
      << "if=none,id=fd0" +
             (s("floppyImagePath").isEmpty()
                  ? ",media=cdrom,readonly=off"
                  : ",file=" + opt(s("floppyImagePath")) + ",format=raw")
      << "-device" << "virtio-blk-device,drive=fd0,removable=on";
    if (b("useEnhancedFramebuffer"))
      a << "-device"
        << QString("nubus-qfb,width=%1,height=%2,depth=%3")
               .arg(c["width"].toInt())
               .arg(c["height"].toInt())
               .arg(c["depth"].toInt());
    else
      a << "-g"
        << QString("%1x%2x%3")
               .arg(c["width"].toInt())
               .arg(c["height"].toInt())
               .arg(c["depth"].toInt() >= 24 ? 24 : c["depth"].toInt());
    if (b("tabletInput"))
      a << "-device" << "virtio-tablet-device";
    if (cdBoot)
      a << "-boot" << "d";
  }
  if (sharing) {
    const auto tag = sharedVolumeName(s("sharedFolderPath"), s("sharedVolumeName"));
    QString dev = ppc ? QStringLiteral("virtio-9p-pci")
                      : QStringLiteral("virtio-9p-device");
    if (ppc && legacy)
      dev += ",addr=0x13";
    else if (ppc && ati && (b("networking") || b("printingEnabled")))
      dev += ",addr=0x14";
    a << "-fsdev"
      << "local,id=share0,security_model=none,path=" +
             fsdevPath(s("sharedFolderPath"))
#ifdef Q_OS_WIN
             + ",macos_compat=on"
#endif
      << "-device"
      << dev + ",fsdev=share0,mount_tag=" + opt(tag);
  }
  a << "-nic" << buildNicArg();
  if (nicModel == QLatin1String("rtl8139") && (b("networking") || b("printingEnabled")))
    a << "-global" << "rtl8139.romfile=" << "-global"
      << "rtl8139.tx-delay-ns=1000000";
  return a;
}
QStringList argumentsFor(const Machine &m, int port, bool silent) {
  return qemuArguments(m, port, silent ? QStringLiteral("none") : QString());
}
QString pippinROMPath() { return dataDirectory() + "/ROMs/pippin.rom"; }
QString resolvePippinROM(const Machine &m) {
  const QString explicitPath =
      m.config["pippinROMPath"].toString().trimmed();
  if (!explicitPath.isEmpty() && QFileInfo(explicitPath).isFile())
    return explicitPath;
  const QString r = runtime();
  for (const QString &candidate :
       {m.folder + "/pippin.rom", m.folder + "/kinka13.rom",
        m.folder + "/bootrom.bin", pippinROMPath(), r + "/pippin.rom"}) {
    if (QFileInfo(candidate).isFile())
      return candidate;
  }
  return {};
}
QString g5GraphicsROMPath(const QString &card) {
  if (card == "atiRadeon9800")
    return dataDirectory() + "/ROMs/ati-radeon-9800.rom";
  if (card == "atiRadeon7000")
    return dataDirectory() + "/ROMs/ati-radeon-7000.rom";
  return {};
}
static bool isReadableG5ROM(const QString &path) {
  if (path.isEmpty())
    return false;
  const QFileInfo info(path);
  return info.isFile() && !info.isSymLink() && info.isReadable() &&
         info.size() > 0 && info.size() <= 1048576;
}
QString resolveG5GraphicsROM(const Machine &m, const QString &cardOverride) {
  const QString card =
      cardOverride.isEmpty() ? m.config["graphicsCard"].toString() : cardOverride;
  if (card != "atiRadeon9800" && card != "atiRadeon7000")
    return {};
  const QString explicitPath =
      m.config["g5GraphicsROMPath"].toString().trimmed();
  if ((cardOverride.isEmpty() ||
       card == m.config["graphicsCard"].toString()) &&
      isReadableG5ROM(explicitPath)) {
    return explicitPath;
  }
  const QStringList bundleNames =
      card == "atiRadeon9800"
          ? QStringList{"ati-radeon-9800.rom", "radeon9800.rom"}
          : QStringList{"ati-radeon-7000.rom", "radeon7000.rom"};
  for (const QString &name : bundleNames) {
    const QString candidate = m.folder + "/" + name;
    if (isReadableG5ROM(candidate))
      return candidate;
  }
  const QString shared = g5GraphicsROMPath(card);
  if (isReadableG5ROM(shared))
    return shared;
  const QString bundled =
      runtime() + "/" +
      (card == "atiRadeon9800" ? QStringLiteral("ati-radeon-9800.rom")
                               : QStringLiteral("ati-radeon-7000.rom"));
  if (isReadableG5ROM(bundled))
    return bundled;
  return {};
}
} // namespace Model
