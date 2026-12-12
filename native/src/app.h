#pragma once
#include "catalog.h"
#include "cli.h"
#include "engine.h"
#include "updater.h"
#include "widgets.h"
#include <functional>
class App : public PWindow {
  Q_OBJECT
public:
  QList<Model::Machine> machines;
  QMap<QString, Engine *> engines;
  QMap<QString, PWindow *> guests;
  int selected = 0;
  bool settingUp = false;
  explicit App(bool directLaunch = false);
  void addMachine(const QString &);
  void startSelected();
  void startDirectLaunch(const CLI::LaunchOptions &opts);
  void requestDirectLaunchStop(bool force = false);
  bool isDirectLaunchMode() const { return directLaunchMode; }
  void showLibrary();
  void showPippinWizard(QWidget *parent = nullptr);
  void showPippinControls(Engine *e, QWidget *parent = nullptr);
  void showEditor(bool create = false, const QString &initialCdPath = {});
  void showMedia(QWidget *parent = nullptr);
  void showSetup();
  void showMachineActions();
  void duplicateSelected();
  void showReportProblem(QWidget *parent = nullptr);
  void showCheckpoints(const Model::Machine &);
  void removeSelected();
  void showPowerActions(Engine *);
  void checkForUpdates(bool manual = true);
  bool requestQuit();
  QJsonObject evidence() const;
  void saveLibrary();
  void render();
  Model::Machine *current();
  Engine *currentEngine() const;
  PWindow *guest(Engine *, int scaleOverride = -1, bool startFullScreen = false);

private:
  friend class Qualification;
  friend class Preview;
  bool directLaunchMode = false;
  CLI::LaunchOptions directLaunchOptions;
  QString directLaunchMachineId;
  std::function<void(QJsonObject &)> directLaunchOverlay;
  bool directLaunchStartFullScreen = false;
  bool directLaunchStopping = false;
  void launchDirectMachine(const Model::Machine &target, bool startFullScreen);
  QWidget *home = nullptr;
  QWidget *machineSidebar = nullptr;
  QBoxLayout *homeColumns = nullptr;
  PLabel *machineCount = nullptr;
  QListWidget *list = nullptr;
  PLabel *nameLabel = nullptr, *statusLabel = nullptr, *details = nullptr,
         *notice = nullptr;
  QWidget *preview = nullptr;
  PButton *startButton = nullptr, *infoButton = nullptr, *mediaButton = nullptr;
  PButton *manageButton = nullptr, *deleteButton = nullptr,
          *powerButton = nullptr;
  QJsonArray catalogRows;
  QStringList unavailablePaths;
  QMap<QString, QImage> livePreviews;
  void buildHome();
  void importMachine();
  void registerMachine(const Model::Machine &);
  void settingsSaved(QJsonObject);
  QJsonArray loadCatalog();
  Model::Machine install(QJsonObject, const QString &name,
                         const QString &destination = {},
                         const QString &targetFamily = {},
                         const QString &targetGraphicsCard = {});
  void showAbout();
  void showUpdateDialog(const Updater::ReleaseInfo &info, bool manual);
  void installUpdate(const Updater::ReleaseInfo &info);
  void showPaste(Engine *, QWidget *parent = nullptr);
  void takeScreenshot(Engine *e, GuestView *screen);
  void handleGuestDrop(Engine *e, PWindow *guestWin, GuestView *screen,
                       const QStringList &paths);
  void select(int);
  void reflowHome();
protected:
  void resizeEvent(QResizeEvent *) override;
  void dragEnterEvent(QDragEnterEvent *) override;
  void dropEvent(QDropEvent *) override;
};
