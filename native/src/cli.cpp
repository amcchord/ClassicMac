#include "cli.h"
#include "CMachineArchive.h"
#include "pippin.h"
#include <QCryptographicHash>
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QUrl>
#include <QUuid>
#include <cstdio>

#ifdef Q_OS_WIN
#include <windows.h>
#endif

using Model::fail;

namespace CLI {

namespace {

const QStringList kDiscExtensions = {
    QStringLiteral("iso"), QStringLiteral("img"), QStringLiteral("toast"),
    QStringLiteral("cdr"), QStringLiteral("bin"), QStringLiteral("cue"),
    QStringLiteral("raw"), QStringLiteral("zip"),
};

constexpr unsigned char kRawSyncHeader[12] = {
    0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00,
};

struct ProgressBridge {
  std::atomic_bool *cancel = nullptr;
  const Library::Progress *progress = nullptr;
  QString label;
};

void cProgressTrampoline(void *rawCtx, int64_t done, int64_t total) {
  auto *bridge = static_cast<ProgressBridge *>(rawCtx);
  if (bridge && bridge->progress && *bridge->progress)
    (*bridge->progress)(bridge->label, qint64(done), qint64(total));
}

bool cCancelTrampoline(void *rawCtx) {
  auto *bridge = static_cast<ProgressBridge *>(rawCtx);
  return bridge && bridge->cancel && bridge->cancel->load();
}

QString resolveBinFromCue(const QString &cuePath) {
  QFile f(cuePath);
  if (!f.open(QFile::ReadOnly))
    fail(QStringLiteral("Could not open .cue file."));
  const QString text = QString::fromUtf8(f.read(262144));
  const QDir cueDir = QFileInfo(cuePath).absoluteDir();
  for (const QString &line : text.split(QRegularExpression(QStringLiteral("[\r\n]+")))) {
    const QString trimmed = line.trimmed();
    if (!trimmed.startsWith(QStringLiteral("FILE "), Qt::CaseInsensitive))
      continue;
    const qsizetype firstQuote = trimmed.indexOf('"');
    if (firstQuote < 0)
      continue;
    const qsizetype lastQuote = trimmed.indexOf('"', firstQuote + 1);
    if (lastQuote <= firstQuote)
      continue;
    const QString rawRef = trimmed.mid(firstQuote + 1, lastQuote - firstQuote - 1);
    const QString fileName = QFileInfo(rawRef).fileName();
    if (fileName.isEmpty())
      continue;
    const QString candidate = cueDir.filePath(fileName);
    if (QFileInfo(candidate).isFile())
      return candidate;
  }
  fail(QStringLiteral("Could not locate the referenced .bin data track for %1.")
           .arg(QFileInfo(cuePath).fileName()));
}

QString fileStamp(const QString &path) {
  const QFileInfo info(path);
  QString canonical = info.canonicalFilePath();
  if (canonical.isEmpty())
    canonical = info.absoluteFilePath();
  const qint64 mtimeMs = info.lastModified().toMSecsSinceEpoch();
  return QStringLiteral("%1|%2|%3")
      .arg(canonical)
      .arg(info.size())
      .arg(mtimeMs);
}

QString sanitizedCacheStem(const QString &path) {
  const QString base = QFileInfo(path).completeBaseName();
  QString out;
  out.reserve(base.size());
  for (QChar ch : base) {
    if (ch.isLetterOrNumber() || ch == '-' || ch == '_' || ch == '.')
      out.append(ch);
    else
      out.append('_');
  }
  while (out.startsWith('.') || out.startsWith('_'))
    out.remove(0, 1);
  while (out.endsWith('.') || out.endsWith('_'))
    out.chop(1);
  if (out.isEmpty())
    return QStringLiteral("disc");
  return out.left(48);
}

QString normalizePathForComparison(const QString &path) {
  const QFileInfo info(path);
  QString canonical = info.canonicalFilePath();
  if (canonical.isEmpty())
    canonical = QDir::cleanPath(info.absoluteFilePath());
#ifdef Q_OS_WIN
  return canonical.toLower();
#else
  return canonical;
#endif
}

Model::Machine autoCreatePippinMachine(QList<Model::Machine> &libraryMachines,
                                       const QString &documentsDir) {
  const QString name = familyDefaultName(QStringLiteral("pippin"));
  Model::Machine created =
      Model::createMachine(name, QStringLiteral("pippin"), 0, documentsDir, {});
  created.config[QStringLiteral("pippinControls")] =
      Pippin::Controls::defaultConfig().toJson();
  created.config = Model::validate(created.config);
  Model::writeJSON(created.folder + QStringLiteral("/config.json"),
                   created.config);
  libraryMachines << created;
  QJsonArray paths;
  QSet<QString> seen;
  {
    QFile existingFile(Model::libraryFile());
    if (existingFile.open(QFile::ReadOnly) && existingFile.size() <= 1048576) {
      for (const auto &entry : QJsonDocument::fromJson(existingFile.readAll()).array()) {
        const QString p = entry.toString();
        if (!p.isEmpty() && !seen.contains(p)) {
          seen.insert(p);
          paths.append(p);
        }
      }
    }
  }
  for (const auto &m : libraryMachines) {
    if (!seen.contains(m.folder)) {
      seen.insert(m.folder);
      paths.append(m.folder);
    }
  }
  Model::writeJSON(Model::libraryFile(), paths);
  return created;
}

} // namespace

QString canonicalFamily(const QString &raw) {
  const QString key = raw.trimmed().toLower();
  if (key == "pippin" || key == "applepippin" || key == "bandaipippin")
    return QStringLiteral("pippin");
  if (key == "powermacg4" || key == "powermac" || key == "ppc" ||
      key == "g4" || key == "mac99" || key == "os9")
    return QStringLiteral("powerMacG4");
  if (key == "powermacosx" || key == "osx" || key == "macosx")
    return QStringLiteral("powerMacOSX");
  if (key == "powermacg5" || key == "g5" || key == "ppc64")
    return QStringLiteral("powerMacG5");
  if (key == "quadra800" || key == "quadra" || key == "q800" || key == "68k")
    return QStringLiteral("quadra800");
  if (key == "powermac7500" || key == "copland" || key == "7500" ||
      key == "pm7500")
    return QStringLiteral("powerMac7500");
  return {};
}

QString familyDefaultName(const QString &family) {
  if (family == "quadra800")
    return QStringLiteral("Mac OS 8.1");
  if (family == "powerMacG4")
    return QStringLiteral("Mac OS 9.2");
  if (family == "powerMacOSX")
    return QStringLiteral("Mac OS X");
  if (family == "powerMacG5")
    return QStringLiteral("Power Mac G5");
  if (family == "powerMac7500")
    return QStringLiteral("Copland D11E4");
  if (family == "pippin")
    return QStringLiteral("Apple Pippin");
  return QStringLiteral("ClassicMac");
}

int parseScaleMode(const QString &raw) {
  const QString key = raw.trimmed().toLower();
  if (key == "sharp")
    return 0;
  if (key == "1x")
    return 1;
  if (key == "2x")
    return 2;
  if (key == "fit")
    return 3;
  return -1;
}

bool isDiscImagePath(const QString &path) {
  return kDiscExtensions.contains(QFileInfo(path).suffix().toLower());
}

bool isClassicBundlePath(const QString &path) {
  return path.endsWith(QStringLiteral(".classic"), Qt::CaseInsensitive);
}

bool isClassicConfigJsonPath(const QString &path) {
  const QFileInfo info(path);
  return info.fileName().compare(QStringLiteral("config.json"),
                                 Qt::CaseInsensitive) == 0 &&
         isClassicBundlePath(info.absolutePath());
}

QString resolveFilesystemPath(const QString &raw, const QString &currentDir) {
  QString value = raw.trimmed();
  if (value.startsWith(QStringLiteral("file://"), Qt::CaseInsensitive)) {
    const QUrl url(value);
    if (url.isLocalFile())
      value = url.toLocalFile();
  }
  if (value == "~")
    value = QDir::homePath();
  else if (value.startsWith(QStringLiteral("~/")) ||
           value.startsWith(QStringLiteral("~\\")))
    value = QDir::homePath() + value.mid(1);
  const QFileInfo info(value);
  if (info.isAbsolute())
    return QDir::cleanPath(info.absoluteFilePath());
  return QDir::cleanPath(QDir(currentDir).absoluteFilePath(value));
}

ParseResult parse(const QStringList &args, const QString &currentDir) {
  ParseResult res;
  bool directLaunch = false;
  QString bareBundlePath;
  bool afterDoubleDash = false;

  auto failUsage = [&](const QString &msg) -> ParseResult {
    res.action = Action::Error;
    res.error = msg;
    return res;
  };

  for (int i = 1; i < args.size(); ++i) {
    const QString &arg = args.at(i);
    if (!afterDoubleDash && arg == QStringLiteral("--")) {
      afterDoubleDash = true;
      continue;
    }

    if (!afterDoubleDash && arg.startsWith('-') && arg != QStringLiteral("-")) {
      QString name = arg;
      QString inlineVal;
      bool hasInline = false;
      if (arg.startsWith(QStringLiteral("--"))) {
        const qsizetype eq = arg.indexOf('=');
        if (eq >= 0) {
          name = arg.left(eq);
          inlineVal = arg.mid(eq + 1);
          hasInline = true;
        }
      }

      auto takeValue = [&](const QString &opt, QString &out) -> bool {
        if (hasInline) {
          out = inlineVal;
          return true;
        }
        if (i + 1 >= args.size()) {
          res = failUsage(QStringLiteral("Missing value for %1.").arg(opt));
          return false;
        }
        out = args.at(++i);
        return true;
      };

      auto setFamily = [&](const QString &fam) -> bool {
        if (!res.options.family.isEmpty() && res.options.family != fam) {
          res = failUsage(QStringLiteral("Multiple machine families specified."));
          return false;
        }
        res.options.family = fam;
        directLaunch = true;
        return true;
      };

      if (name == "-h" || name == "--help") {
        res.action = Action::Help;
        return res;
      }
      if (name == "--version") {
        res.action = Action::Version;
        return res;
      }
      if (name == "--list-machines") {
        res.action = Action::ListMachines;
        return res;
      }
      if (name == "-l" || name == "--launch") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        directLaunch = true;
        continue;
      }
      if (name == "-f" || name == "--fullscreen") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        res.options.fullScreen = true;
        directLaunch = true;
        continue;
      }
      if (name == "--windowed") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        res.options.windowed = true;
        directLaunch = true;
        continue;
      }
      if (name == "--keep-open") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        res.options.keepOpen = true;
        directLaunch = true;
        continue;
      }
      if (name == "--force-exit") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        res.options.forceExit = true;
        directLaunch = true;
        continue;
      }
      if (name == "--boot-cd") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (res.options.bootFromCD == 0)
          return failUsage(QStringLiteral("--boot-cd and --no-boot-cd cannot be used together."));
        res.options.bootFromCD = 1;
        directLaunch = true;
        continue;
      }
      if (name == "--no-boot-cd") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (res.options.bootFromCD == 1)
          return failUsage(QStringLiteral("--boot-cd and --no-boot-cd cannot be used together."));
        res.options.bootFromCD = 0;
        directLaunch = true;
        continue;
      }
      if (name == "-m" || name == "--machine") {
        QString val;
        if (!takeValue(name, val))
          return res;
        if (val.trimmed().isEmpty())
          return failUsage(QStringLiteral("Missing value for %1.").arg(name));
        if (!res.options.machineSelector.isEmpty())
          return failUsage(QStringLiteral("Multiple machine targets specified."));
        res.options.machineSelector = val;
        directLaunch = true;
        continue;
      }
      if (name == "--family") {
        QString val;
        if (!takeValue(name, val))
          return res;
        const QString fam = canonicalFamily(val);
        if (fam.isEmpty())
          return failUsage(QStringLiteral("Unknown machine family: %1").arg(val));
        if (!setFamily(fam))
          return res;
        continue;
      }
      if (name == "--pippin") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (!setFamily(QStringLiteral("pippin")))
          return res;
        continue;
      }
      if (name == "--ppc" || name == "--powermac" || name == "--g4") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (!setFamily(QStringLiteral("powerMacG4")))
          return res;
        continue;
      }
      if (name == "--osx") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (!setFamily(QStringLiteral("powerMacOSX")))
          return res;
        continue;
      }
      if (name == "--g5") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (!setFamily(QStringLiteral("powerMacG5")))
          return res;
        continue;
      }
      if (name == "--quadra") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (!setFamily(QStringLiteral("quadra800")))
          return res;
        continue;
      }
      if (name == "--copland") {
        if (hasInline)
          return failUsage(QStringLiteral("%1 does not take a value.").arg(name));
        if (!setFamily(QStringLiteral("powerMac7500")))
          return res;
        continue;
      }
      if (name == "--cd" || name == "--disc") {
        QString val;
        if (!takeValue(name, val))
          return res;
        if (val.trimmed().isEmpty())
          return failUsage(QStringLiteral("Missing path for %1.").arg(name));
        if (!res.options.rawDiscPath.isEmpty())
          return failUsage(QStringLiteral("Multiple disc images specified."));
        res.options.rawDiscPath = resolveFilesystemPath(val, currentDir);
        directLaunch = true;
        continue;
      }
      if (name == "--rom") {
        QString val;
        if (!takeValue(name, val))
          return res;
        if (val.trimmed().isEmpty())
          return failUsage(QStringLiteral("Missing path for %1.").arg(name));
        res.options.pippinROMPath = resolveFilesystemPath(val, currentDir);
        directLaunch = true;
        continue;
      }
      if (name == "--video-out") {
        QString val;
        if (!takeValue(name, val))
          return res;
        const QString mode = val.trimmed().toLower();
        if (!QStringList{"ntsc", "pal", "vga"}.contains(mode))
          return failUsage(QStringLiteral("Invalid --video-out '%1'. Expected ntsc, pal, or vga.").arg(val));
        res.options.pippinVideoOut = mode;
        directLaunch = true;
        continue;
      }
      if (name == "--ram") {
        QString val;
        if (!takeValue(name, val))
          return res;
        bool ok = false;
        const int mb = val.trimmed().toInt(&ok);
        if (!ok || mb <= 0)
          return failUsage(QStringLiteral("Invalid --ram '%1'. Expected a positive integer in MB.").arg(val));
        res.options.ramMB = mb;
        directLaunch = true;
        continue;
      }
      if (name == "--shared-folder") {
        QString val;
        if (!takeValue(name, val))
          return res;
        if (val.trimmed().isEmpty())
          return failUsage(QStringLiteral("Missing path for %1.").arg(name));
        res.options.sharedFolderPath = resolveFilesystemPath(val, currentDir);
        directLaunch = true;
        continue;
      }
      if (name == "--scale") {
        QString val;
        if (!takeValue(name, val))
          return res;
        const int mode = parseScaleMode(val);
        if (mode < 0)
          return failUsage(QStringLiteral("Invalid --scale '%1'. Expected sharp, 1x, 2x, or fit.").arg(val));
        res.options.scaleMode = mode;
        directLaunch = true;
        continue;
      }
      return failUsage(QStringLiteral("Unknown option: %1").arg(arg));
    }

    const QString resolved = resolveFilesystemPath(arg, currentDir);
    if (isClassicConfigJsonPath(resolved)) {
      if (!res.options.machineSelector.isEmpty())
        return failUsage(QStringLiteral("Multiple machine targets specified."));
      res.options.machineSelector = QFileInfo(resolved).absolutePath();
      directLaunch = true;
    } else if (isClassicBundlePath(resolved)) {
      if (!res.options.machineSelector.isEmpty())
        return failUsage(QStringLiteral("Multiple machine targets specified."));
      res.options.machineSelector = resolved;
      bareBundlePath = resolved;
    } else if (isDiscImagePath(resolved)) {
      if (!res.options.rawDiscPath.isEmpty())
        return failUsage(QStringLiteral("Multiple disc images specified."));
      res.options.rawDiscPath = resolved;
      directLaunch = true;
    } else {
      return failUsage(QStringLiteral(
          "Unexpected argument '%1'. Pass a .classic bundle, .classic/config.json, a disc image (.iso/.bin/.cue/.zip/.toast/.cdr/.img/.raw), or use --machine.")
                           .arg(arg));
    }
  }

  if (res.options.fullScreen && res.options.windowed)
    return failUsage(QStringLiteral("--fullscreen and --windowed cannot be used together."));

  if (!directLaunch) {
    res.action = Action::Gui;
    res.openBundlePath = bareBundlePath;
  } else {
    res.action = Action::Launch;
  }
  return res;
}

QString usageText() {
  return QStringLiteral(
      "ClassicMac " CLASSICMAC_VERSION " — Command-line & Frontend Launcher\n\n"
      "Usage:\n"
      "  classicmac [options] [Machine.classic | Machine.classic/config.json] [disc-image]\n"
      "  classicmac --list-machines\n"
      "  classicmac --help | --version\n\n"
      "Options:\n"
      "  -l, --launch                 Direct-launch mode (no Home window; exit when VM stops)\n"
      "  -f, --fullscreen             Start directly in Full Screen mode (implies --launch)\n"
      "      --windowed               Start in windowed mode\n"
      "  -m, --machine <target>       Target .classic path, config.json, UUID, or machine name\n"
      "      --family <family>        pippin | powerMacG4 | powerMacOSX | powerMacG5 | quadra800 | powerMac7500\n"
      "      --pippin                 Shorthand for --family pippin\n"
      "      --ppc, --powermac, --g4  Shorthand for --family powerMacG4\n"
      "      --osx                    Shorthand for --family powerMacOSX\n"
      "      --g5                     Shorthand for --family powerMacG5\n"
      "      --quadra                 Shorthand for --family quadra800\n"
      "      --copland                Shorthand for --family powerMac7500 (macOS only)\n"
      "      --cd, --disc <path>      Session-only CD/disc (.iso/.img/.toast/.cdr/.bin/.cue/.raw/.zip)\n"
      "      --boot-cd / --no-boot-cd Override bootFromCD for this session only\n"
      "      --rom <path>             Session-only 4 MB Pippin Kinka ROM override\n"
      "      --video-out <mode>       Session-only Pippin video mode: ntsc | pal | vga\n"
      "      --ram <MB>               Session-only RAM override (clamped to machine family limits)\n"
      "      --shared-folder <dir>    Session-only host shared folder (Linux)\n"
      "      --scale <mode>           Session-only guest scale: sharp | 1x | 2x | fit\n"
      "      --keep-open              Keep ClassicMac open after the guest exits\n"
      "      --force-exit             Force-stop QEMU immediately when closing in direct-launch mode\n"
      "      --list-machines          Print machines in your library and exit\n"
      "      --version                Print ClassicMac version and exit\n"
      "  -h, --help                   Show this help and exit\n\n"
      "LaunchBox / Frontend Examples:\n"
      "  Apple / Bandai Pippin (ROMs = .iso / .cue / .bin / .zip):\n"
      "    ClassicMac.exe --launch --fullscreen --pippin --cd \"C:\\Games\\Pippin\\Game.zip\"\n\n"
      "  PowerPC Mac (Mac OS 9 with ATI 3D, ROMs = game CD images):\n"
      "    ClassicMac.exe --launch --fullscreen --machine \"Mac OS 9.2\" --cd \"C:\\Games\\Mac\\Game.iso\"\n\n"
      "  Per-game .classic bundle (import Machine.classic\\config.json in LaunchBox):\n"
      "    ClassicMac.exe --launch --fullscreen \"C:\\VMs\\Game.classic\\config.json\"\n");
}

QList<Model::Machine> loadLibraryMachines() {
  QList<Model::Machine> result;
  QFile f(Model::libraryFile());
  if (!f.open(QFile::ReadOnly) || f.size() > 1048576)
    return result;
  const auto paths = QJsonDocument::fromJson(f.readAll()).array();
  for (const auto &p : paths) {
    try {
      auto m = Model::readMachine(p.toString());
      bool duplicate = false;
      for (const auto &old : result)
        duplicate |= old.id() == m.id();
      if (!duplicate)
        result << m;
    } catch (const std::exception &) {
    }
  }
  return result;
}

QString formatMachineList(const QList<Model::Machine> &machines) {
  if (machines.isEmpty())
    return QStringLiteral("No machines in ClassicMac library.\n");
  QStringList lines;
  for (const auto &m : machines) {
    lines << QStringLiteral("%1\t%2\t%3\t%4")
                 .arg(m.name(), m.family(), m.id(), m.folder);
  }
  return lines.join('\n') + '\n';
}

ResolvedMachine resolveTargetMachine(const LaunchOptions &opts,
                                     QList<Model::Machine> &libraryMachines,
                                     const QString &currentDir,
                                     const QString &documentsDir) {
  auto verifyFamily = [&](const Model::Machine &m) {
    if (!opts.family.isEmpty() && m.family() != opts.family)
      fail(QStringLiteral("Machine '%1' is %2, which does not match --family %3.")
               .arg(m.name(), m.family(), opts.family));
  };

  if (!opts.machineSelector.isEmpty()) {
    const QString trimmed = opts.machineSelector.trimmed();
    QString candidatePath = resolveFilesystemPath(trimmed, currentDir);
    if (isClassicConfigJsonPath(candidatePath))
      candidatePath = QFileInfo(candidatePath).absolutePath();
    const bool looksLikePath =
        trimmed.contains('/') || trimmed.contains('\\') ||
        trimmed.startsWith(QStringLiteral("file://"), Qt::CaseInsensitive) ||
        trimmed.endsWith(QStringLiteral(".classic"), Qt::CaseInsensitive) ||
        trimmed.endsWith(QStringLiteral("config.json"), Qt::CaseInsensitive);

    const QFileInfo info(candidatePath);
    if (info.isDir() && isClassicBundlePath(candidatePath)) {
      const QString normTarget = normalizePathForComparison(candidatePath);
      for (const auto &m : libraryMachines) {
        if (normalizePathForComparison(m.folder) == normTarget) {
          verifyFamily(m);
          return {m, true};
        }
      }
      Model::Machine loaded = Model::readMachine(candidatePath);
      verifyFamily(loaded);
      return {loaded, false};
    }
    if (looksLikePath)
      fail(QStringLiteral("Machine bundle not found: %1").arg(candidatePath));

    const QUuid asUuid = QUuid::fromString(trimmed);
    if (!asUuid.isNull()) {
      for (const auto &m : libraryMachines) {
        if (QUuid::fromString(m.id()) == asUuid) {
          verifyFamily(m);
          return {m, true};
        }
      }
    }

    QList<Model::Machine> nameMatches;
    for (const auto &m : libraryMachines) {
      if (m.name().compare(trimmed, Qt::CaseInsensitive) == 0)
        nameMatches << m;
    }
    if (nameMatches.size() > 1) {
      QStringList choices;
      for (const auto &m : nameMatches)
        choices << QStringLiteral("%1 (%2)").arg(m.name(), m.id());
      fail(QStringLiteral("Multiple machines named '%1': %2. Specify a UUID or .classic path.")
               .arg(trimmed, choices.join(QStringLiteral(", "))));
    }
    if (nameMatches.size() == 1) {
      verifyFamily(nameMatches.first());
      return {nameMatches.first(), true};
    }

    QList<Model::Machine> stemMatches;
    for (const auto &m : libraryMachines) {
      if (QFileInfo(m.folder).completeBaseName().compare(trimmed, Qt::CaseInsensitive) == 0)
        stemMatches << m;
    }
    if (stemMatches.size() > 1) {
      QStringList choices;
      for (const auto &m : stemMatches)
        choices << QStringLiteral("%1 (%2)").arg(QFileInfo(m.folder).fileName(), m.id());
      fail(QStringLiteral("Multiple machine bundles match '%1': %2. Specify a UUID or full path.")
               .arg(trimmed, choices.join(QStringLiteral(", "))));
    }
    if (stemMatches.size() == 1) {
      verifyFamily(stemMatches.first());
      return {stemMatches.first(), true};
    }

    fail(QStringLiteral("No ClassicMac machine matched '%1'.").arg(trimmed));
  }

  auto pickForFamily = [&](const QString &fam) -> ResolvedMachine {
    const QString defName = familyDefaultName(fam);
    for (const auto &m : libraryMachines) {
      if (m.family() == fam && m.name().compare(defName, Qt::CaseInsensitive) == 0)
        return {m, true};
    }
    for (const auto &m : libraryMachines) {
      if (m.family() == fam)
        return {m, true};
    }
    if (fam == QLatin1String("pippin")) {
      return {autoCreatePippinMachine(libraryMachines, documentsDir), true};
    }
    fail(QStringLiteral("No %1 machine was found in your library. Create one in ClassicMac or pass --machine <path.classic>.")
             .arg(fam));
  };

  if (!opts.family.isEmpty()) {
    if (opts.family == QLatin1String("powerMac7500"))
      fail(QStringLiteral("Copland (Power Mac 7500) requires the macOS edition."));
    return pickForFamily(opts.family);
  }

  QList<Model::Machine> launchable;
  for (const auto &m : libraryMachines) {
    if (m.family() != QLatin1String("powerMac7500"))
      launchable << m;
  }

  if (!opts.rawDiscPath.isEmpty()) {
    if (launchable.size() == 1)
      return {launchable.first(), true};
    QSet<QString> families;
    for (const auto &m : launchable)
      families.insert(m.family());
    if (families.size() == 1 && families.contains(QStringLiteral("pippin")))
      return pickForFamily(QStringLiteral("pippin"));
    if (families.size() == 1 && families.contains(QStringLiteral("powerMacG4")))
      return pickForFamily(QStringLiteral("powerMacG4"));
    if (launchable.isEmpty())
      fail(QStringLiteral("No machines are configured in your library. Pass --pippin to auto-create an Apple Pippin console, or create a machine in ClassicMac first."));
    fail(QStringLiteral("Multiple machine models exist in your library. Specify --pippin, --ppc, or --machine <name|path|uuid>."));
  }

  if (launchable.size() == 1)
    return {launchable.first(), true};
  if (libraryMachines.isEmpty())
    fail(QStringLiteral("No machines are configured in your ClassicMac library. Pass --machine <path.classic> or --pippin."));
  fail(QStringLiteral("Multiple machines exist in your library. Specify --machine <name|path|uuid>, --family, or a .classic path."));
}

QJsonObject applySessionOverrides(const QJsonObject &baseConfig,
                                  const LaunchOptions &opts,
                                  const QString &preparedDiscPath) {
  QJsonObject c = baseConfig;
  const QString fam = c[QStringLiteral("machineFamily")].toString();

  if (fam == QLatin1String("powerMac7500"))
    fail(QStringLiteral("Copland requires the macOS edition."));

  if (!opts.pippinROMPath.isEmpty()) {
    if (fam != QLatin1String("pippin"))
      fail(QStringLiteral("--rom can only be used with Apple / Bandai Pippin machines."));
    const QFileInfo romInfo(opts.pippinROMPath);
    if (!romInfo.isFile() || romInfo.size() != 4194304)
      fail(QStringLiteral("Pippin boot ROMs must be exactly 4 MB (4,194,304 bytes)."));
    c[QStringLiteral("pippinROMPath")] = romInfo.canonicalFilePath().isEmpty()
                                             ? romInfo.absoluteFilePath()
                                             : romInfo.canonicalFilePath();
  }
  if (!opts.pippinVideoOut.isEmpty()) {
    if (fam != QLatin1String("pippin"))
      fail(QStringLiteral("--video-out can only be used with Apple / Bandai Pippin machines."));
    c[QStringLiteral("pippinVideoOut")] = opts.pippinVideoOut;
  }
  if (opts.ramMB > 0)
    c[QStringLiteral("ramMB")] = opts.ramMB;

  if (!opts.sharedFolderPath.isEmpty()) {
    if (!Model::supportsHostSharing())
      fail(QStringLiteral("--shared-folder is not supported on Windows."));
    if (fam == QLatin1String("powerMacOSX") || fam == QLatin1String("pippin"))
      fail(QStringLiteral("--shared-folder is not supported for %1.").arg(fam));
    const QFileInfo sf(opts.sharedFolderPath);
    if (!sf.exists() || !sf.isDir())
      fail(QStringLiteral("Shared folder does not exist or is not a directory: %1")
               .arg(opts.sharedFolderPath));
    c[QStringLiteral("sharedFolderPath")] = sf.canonicalFilePath().isEmpty()
                                                ? sf.absoluteFilePath()
                                                : sf.canonicalFilePath();
  }

  const QString effectiveDisc =
      !preparedDiscPath.isEmpty() ? preparedDiscPath : opts.rawDiscPath;
  if (!effectiveDisc.isEmpty()) {
    c[QStringLiteral("cdImagePath")] = effectiveDisc;
  }

  if (opts.bootFromCD >= 0) {
    const bool bootCD = opts.bootFromCD > 0;
    if (bootCD && c[QStringLiteral("cdImagePath")].toString().trimmed().isEmpty())
      fail(QStringLiteral("--boot-cd requires a CD or disc image."));
    c[QStringLiteral("bootFromCD")] = bootCD;
  } else if (!effectiveDisc.isEmpty()) {
    c[QStringLiteral("bootFromCD")] = (fam == QLatin1String("pippin"));
  }

  return Model::validate(c);
}

bool isRaw2352Disc(const QString &path) {
  const QFileInfo info(path);
  if (!info.isFile() || info.size() < 2352 || (info.size() % 2352) != 0)
    return false;
  QFile f(path);
  if (!f.open(QFile::ReadOnly))
    return false;
  const QByteArray hdr = f.read(12);
  return hdr.size() == 12 &&
         std::memcmp(hdr.constData(), kRawSyncHeader, 12) == 0;
}

bool needsDiscPreparation(const QString &sourcePath) {
  const QString ext = QFileInfo(sourcePath).suffix().toLower();
  if (ext == "zip" || ext == "cue" || ext == "bin" || ext == "raw")
    return true;
  return isRaw2352Disc(sourcePath);
}

QString discCacheDirectory() {
  const QString dir = Model::dataDirectory() + QStringLiteral("/CLIDiscs");
  QDir().mkpath(dir);
  return dir;
}

QString cachedIsoPath(const QString &sourcePath, const QString &cacheDir) {
  QString stamp = fileStamp(sourcePath);
  if (QFileInfo(sourcePath).suffix().toLower() == QLatin1String("cue")) {
    stamp += QStringLiteral("||") + fileStamp(resolveBinFromCue(sourcePath));
  }
  const QByteArray digest =
      QCryptographicHash::hash(stamp.toUtf8(), QCryptographicHash::Sha256).toHex();
  const QString shortHash = QString::fromLatin1(digest.left(16));
  return QDir(cacheDir).filePath(
      QStringLiteral("%1-%2.iso").arg(sanitizedCacheStem(sourcePath), shortHash));
}

QString prepareDiscImage(const QString &sourcePath, std::atomic_bool &cancel,
                         const Library::Progress &progress,
                         const QString &cacheDir) {
  const QFileInfo info(sourcePath);
  if (!info.isFile())
    fail(QStringLiteral("Disc image not found: %1").arg(sourcePath));
  const QString ext = info.suffix().toLower();
  if (!kDiscExtensions.contains(ext))
    fail(QStringLiteral("Unsupported disc image extension '.%1'.").arg(ext));

  if (!needsDiscPreparation(sourcePath))
    return info.canonicalFilePath().isEmpty() ? info.absoluteFilePath()
                                              : info.canonicalFilePath();

  const QString destIso = cachedIsoPath(sourcePath, cacheDir);
  const QFileInfo destInfo(destIso);
  if (destInfo.isFile() && destInfo.size() >= 2048)
    return destIso;

  if (!QDir().mkpath(cacheDir))
    fail(QStringLiteral("Could not create CLI disc cache directory."));

  ProgressBridge bridge{&cancel, &progress, QStringLiteral("Preparing disc")};
  char errBuf[512] = {0};
  const QByteArray srcUtf8 = sourcePath.toUtf8();
  const QByteArray dstUtf8 = destIso.toUtf8();
  const bool ok = (ext == QLatin1String("zip"))
                      ? cm_extract_pippin_zip_to_iso(
                            srcUtf8.constData(), dstUtf8.constData(),
                            cProgressTrampoline, cCancelTrampoline, &bridge,
                            errBuf, sizeof(errBuf))
                      : cm_convert_raw_bin_to_iso(
                            srcUtf8.constData(), dstUtf8.constData(),
                            cProgressTrampoline, cCancelTrampoline, &bridge,
                            errBuf, sizeof(errBuf));
  if (!ok) {
    const QString msg = QString::fromUtf8(errBuf).trimmed();
    fail(msg.isEmpty() ? QStringLiteral("Could not prepare disc image.") : msg);
  }
  return destIso;
}

void attachParentConsole() {
#ifdef Q_OS_WIN
  if (AttachConsole(ATTACH_PARENT_PROCESS)) {
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    if (!out || out == INVALID_HANDLE_VALUE ||
        GetFileType(out) == FILE_TYPE_UNKNOWN) {
      (void)std::freopen("CONOUT$", "w", stdout);
    }
    HANDLE err = GetStdHandle(STD_ERROR_HANDLE);
    if (!err || err == INVALID_HANDLE_VALUE ||
        GetFileType(err) == FILE_TYPE_UNKNOWN) {
      (void)std::freopen("CONOUT$", "w", stderr);
    }
  }
#endif
}

} // namespace CLI
