#pragma once
#include "catalog.h"
#include "machine.h"
#include <QDir>
#include <QJsonObject>
#include <QList>
#include <QString>
#include <QStringList>
#include <atomic>

namespace CLI {

struct LaunchOptions {
  QString machineSelector;
  QString family;
  QString rawDiscPath;
  int bootFromCD = -1; // -1 = unset, 0 = false, 1 = true
  QString pippinROMPath;
  QString pippinVideoOut;
  int ramMB = 0; // 0 = unset
  QString sharedFolderPath;
  int scaleMode = -1; // -1 = unset, 0 = sharp, 1 = 1x, 2 = 2x, 3 = fit
  bool fullScreen = false;
  bool windowed = false;
  bool keepOpen = false;
  bool forceExit = false;
};

enum class Action {
  Gui,
  Help,
  Version,
  ListMachines,
  Launch,
  Error,
};

struct ParseResult {
  Action action = Action::Gui;
  QString openBundlePath;
  LaunchOptions options;
  QString error;
};

struct ResolvedMachine {
  Model::Machine machine;
  bool inLibrary = false;
};

QString canonicalFamily(const QString &raw);
QString familyDefaultName(const QString &family);
int parseScaleMode(const QString &raw);
bool isDiscImagePath(const QString &path);
bool isClassicBundlePath(const QString &path);
bool isClassicConfigJsonPath(const QString &path);
QString resolveFilesystemPath(const QString &raw,
                              const QString &currentDir = QDir::currentPath());

ParseResult parse(const QStringList &args,
                  const QString &currentDir = QDir::currentPath());
QString usageText();

QList<Model::Machine> loadLibraryMachines();
QString formatMachineList(const QList<Model::Machine> &machines);

ResolvedMachine resolveTargetMachine(
    const LaunchOptions &opts, QList<Model::Machine> &libraryMachines,
    const QString &currentDir = QDir::currentPath(),
    const QString &documentsDir = Model::documents());

QJsonObject applySessionOverrides(const QJsonObject &baseConfig,
                                  const LaunchOptions &opts,
                                  const QString &preparedDiscPath = {});

bool isRaw2352Disc(const QString &path);
bool needsDiscPreparation(const QString &sourcePath);
QString discCacheDirectory();
QString cachedIsoPath(const QString &sourcePath,
                      const QString &cacheDir = discCacheDirectory());
QString prepareDiscImage(const QString &sourcePath, std::atomic_bool &cancel,
                         const Library::Progress &progress,
                         const QString &cacheDir = discCacheDirectory());

void attachParentConsole();

} // namespace CLI
