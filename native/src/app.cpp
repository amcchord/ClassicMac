#include "app.h"
#include "diagnostics.h"
#include "display.h"
#include "iso_probe.h"
#include "pippin.h"
#include "printer.h"
#include "transfer_meter.h"
#include <QDesktopServices>
#include <QDirIterator>
#include <QDragEnterEvent>
#include <QDropEvent>
#include <QHostAddress>
#include <QMimeData>
#include <QRandomGenerator>
#include <QStackedWidget>
#include <QStandardPaths>
#include <QtConcurrent>
#include <QtMath>
#include <optional>
#ifdef Q_OS_WIN
#include <windows.h>
#else
#include <unistd.h>
#endif
using Model::fail;
using namespace Platinum;
static bool isUsefulPreview(const QImage &image) {
  if (image.isNull() || image.width() <= 0 || image.height() <= 0)
    return false;
  QRgb first = 0;
  bool hasFirst = false, nonBlack = false, varied = false;
  const int cols = std::min(9, image.width());
  const int rows = std::min(9, image.height());
  for (int r = 0; r < rows; ++r) {
    const int y = ((r * 2 + 1) * image.height()) / (2 * rows);
    for (int c = 0; c < cols; ++c) {
      const int x = ((c * 2 + 1) * image.width()) / (2 * cols);
      const QRgb px = image.pixel(x, y);
      if (!hasFirst) {
        first = px;
        hasFirst = true;
      } else if (px != first) {
        varied = true;
      }
      if (qRed(px) > 12 || qGreen(px) > 12 || qBlue(px) > 12)
        nonBlack = true;
      if (nonBlack && varied)
        return true;
    }
  }
  return false;
}
static void performAction(const std::function<void()> &action) {
  try { action(); }
  catch (const std::exception &error) {
    problem(QApplication::activeWindow(), QString::fromUtf8(error.what()));
  }
}
static QString iconName(const QString &f) {
  return f == "oldworldPpc" ? "powermac_7500"
         : f == "quadra800" || f == "compact68k" || f == "windowsPC" ? "quadra_800"
         : f == "powerMac7500" ? "powermac_7500"
         : f == "powerMacG5"   ? "powermac_g5"
         : f == "pippin"       ? "apple_pippin"
                               : "powermac_g4";
}
static QString modelName(const QString &f) {
  return f == "compact68k" ? "Compact Macintosh"
         : f == "windowsPC" ? "Windows PC"
         : f == "oldworldPpc" ? "Power Mac 7500"
         : f == "quadra800" ? "Quadra 800"
         : f == "powerMac7500" ? "Power Mac 7500"
         : f == "powerMacOSX"  ? "Power Mac G4 — Mac OS X"
         : f == "powerMacG5"   ? "Power Mac G5 — Mac OS X"
         : f == "pippin"       ? "Apple / Bandai Pippin"
                               : "Power Mac G4";
}
class MachineDelegate : public QStyledItemDelegate {
public:
  App *app;
  explicit MachineDelegate(App *a) : QStyledItemDelegate(a), app(a) {}
  QSize sizeHint(const QStyleOptionViewItem &,
                 const QModelIndex &) const override {
    return {240, 40};
  }
  void paint(QPainter *q, const QStyleOptionViewItem &o,
             const QModelIndex &index) const override {
    auto m = app->machines.value(index.row());
    Pixels p(o.rect.width(), 40,
             o.state & QStyle::State_Selected ? 0xffccccff : 0xffffffff);
    text(p, elide(m.name(), p.w() - 52), 45, 17);
    auto e = app->engines.value(m.id());
    text(p, e ? (e->forcedStopRequested() ? "Stopping…" :
                 e->stoppingRequested() ? "Shutting down…" :
                 e->paused ? "Paused" : "Running now") : modelName(m.family()),
         45, 31, 0xff555555, "small");
    QPainter painter(&p.image);
    painter.drawImage(5, 4,
                      cachedIcon(":/" + iconName(m.family()) + "-32.png"));
    if (e) {
      painter.fillRect(31, 29, 7, 7, Qt::black);
      painter.fillRect(32, 30, 5, 5,
                       e->paused ? QColor(0xff8600) : QColor(0x00a600));
      painter.fillRect(33, 31, 1, 1, Qt::white);
    }
    q->save();
    q->setRenderHint(QPainter::SmoothPixmapTransform, false);
    q->drawImage(o.rect.topLeft(), p.image);
    q->restore();
  }
};
class Preview : public QWidget {
public:
  App *app;
  QString cachedPath;
  QDateTime cachedModified;
  qint64 cachedSize = -1;
  QImage cachedImage;
  explicit Preview(App *a) : QWidget(a), app(a) {
    setAccessibleName("Mac preview");
    setMinimumSize(200, 150);
    setMaximumHeight(300);
    setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
  }
  QSize sizeHint() const override { return {400, 300}; }
  bool hasHeightForWidth() const override { return true; }
  int heightForWidth(int w) const override { return std::clamp(w * 3 / 4, 150, 300); }
  QImage loadCachedPreview(const QString &folder) {
    try {
      const auto path = Model::machineFile(folder, "preview.png");
      const QFileInfo info(path);
      if (!info.exists() || info.size() > 16 * 1048576) {
        if (cachedPath == path) {
          cachedPath.clear();
          cachedModified = {};
          cachedSize = -1;
          cachedImage = {};
        }
        return {};
      }
      if (cachedPath != path || cachedSize != info.size() ||
          cachedModified != info.lastModified()) {
        QImage loaded;
        loaded.load(path);
        cachedPath = path;
        cachedSize = info.size();
        cachedModified = info.lastModified();
        cachedImage = loaded;
      }
      return cachedImage;
    } catch (const std::exception &) {
      return {};
    }
  }
  void paintEvent(QPaintEvent *) override {
    Pixels p(width(), height(), 0xff63639c);
    sunken(p);
    auto m = app->current();
    QImage image;
    if (auto e = app->currentEngine()) {
      if (isUsefulPreview(e->vnc.frame))
        image = e->vnc.frame;
      else
        image = app->livePreviews.value(e->machine.id());
      if (image.isNull() && m)
        image = loadCachedPreview(m->folder);
    } else if (m) {
      image = loadCachedPreview(m->folder);
    }
    QPainter q(&p.image);
    q.setRenderHint(QPainter::SmoothPixmapTransform, false);
    if (!image.isNull()) {
      auto size = image.size();
      size.scale(width() - 4, height() - 4, Qt::KeepAspectRatio);
      q.drawImage(QRect(QPoint((width() - size.width()) / 2,
                               (height() - size.height()) / 2), size), image);
    }
    else {
      q.drawImage(
          (width() - 32) / 2, height() / 2 - 30,
          cachedIcon(":/" + iconName(m ? m->family() : "powerMacG4") + "-32.png"));
      const auto hint = m ? "Start up to see your Mac's screen."
                          : "Choose a Mac from the Library.";
      text(p, elide(hint, width() - 24, "small"),
           std::max(12, (width() - textWidth(hint, "small")) / 2),
           height() / 2 + 22, 0xffffffff, "small");
    }
    QPainter(this).drawImage(0, 0, p.image);
  }
  void mouseDoubleClickEvent(QMouseEvent *) override {
    performAction([this] { app->startSelected(); });
  }
};
template <class T>
static T
background(QWidget *parent, const QString &title,
           const std::function<T(std::atomic_bool &, Library::Progress)> &job,
           bool cancellable = true) {
  PDialog d(title, {480, 190}, parent);
  auto v = dialogLayout(&d);
  auto status = label("Preparing…", &d, "regular", true);
  auto bar = new PProgress(&d);
  v->addWidget(status);
  v->addWidget(bar);
  v->addStretch();
  std::atomic_bool cancel = false;
  bool finished = false;
  auto pause = button("Pause", [&] { cancel = true; }, &d);
  pause->setVisible(cancellable);
  buttonRow(v, {pause});
  d.canClose = [&] {
    if (!finished)
      cancel = true;
    return finished;
  };
  struct Result {
    std::optional<T> value;
    QString error;
  };
  QFutureWatcher<Result> watcher;
  auto progress = [&](QString phase, qint64 complete, qint64 total) {
    QMetaObject::invokeMethod(
        &d,
        [=] {
          status->setText(
              phase + QString("… %1%").arg(total ? complete * 100 / total : 0));
          bar->setValue(total ? double(complete) / total : -1);
        },
        Qt::QueuedConnection);
  };
  auto future = QtConcurrent::run([&]() -> Result {
    try {
      return {job(cancel, progress), {}};
    } catch (const std::exception &e) {
      return {{}, QString::fromUtf8(e.what())};
    } catch (...) {
      return {{}, "The operation could not complete."};
    }
  });
  QObject::connect(&watcher, &QFutureWatcher<Result>::finished, &d, [&] {
    finished = true;
    d.done();
  });
  watcher.setFuture(future);
  d.exec();
  if (!finished) {
    cancel = true;
    future.waitForFinished();
  }
  auto result = future.result();
  if (!result.error.isEmpty())
    fail(result.error);
  return *result.value;
}
App::App(bool directLaunch)
    : PWindow("ClassicMac", {940, 700}), directLaunchMode(directLaunch) {
  setMinimumSize(360, 240);
  setAcceptDrops(true);
  setWindowIcon(QIcon(":/app.png"));
  QFile f(Model::libraryFile());
  if (f.open(QFile::ReadOnly) && f.size() <= 1048576) {
    auto paths = QJsonDocument::fromJson(f.readAll()).array();
    for (auto p : paths) {
      try {
        auto m = Model::readMachine(p.toString());
        bool duplicate = false;
        for (auto old : machines)
          duplicate |= old.id() == m.id();
        if (!duplicate)
          machines << m;
      } catch (const std::exception &e) {
        unavailablePaths << p.toString();
        qWarning("Skipped unavailable library machine: %s", e.what());
      }
    }
  }
  buildHome();
  canClose = [this] { return requestQuit(); };
  render();
  if (!directLaunchMode) {
    QTimer::singleShot(0, this, [this] {
      if (machines.isEmpty() && qEnvironmentVariableIsEmpty("CLASSICMAC_QUALIFY"))
        showSetup();
    });
    QTimer::singleShot(1500, this, [this] {
      const auto settings = Updater::loadSettings();
      if (Updater::shouldAutoCheck(settings))
        checkForUpdates(false);
    });
  }
}
Model::Machine *App::current() {
  return selected >= 0 && selected < machines.size() ? &machines[selected]
                                                     : nullptr;
}
Engine *App::currentEngine() const {
  return selected >= 0 && selected < machines.size()
             ? engines.value(machines[selected].id())
             : nullptr;
}
void App::saveLibrary() {
  QJsonArray paths;
  for (const auto &path : unavailablePaths)
    paths.append(path);
  for (auto m : machines)
    paths.append(m.folder);
  Model::writeJSON(Model::libraryFile(), paths);
}
void App::registerMachine(const Model::Machine &m) {
  unavailablePaths.removeAll(m.folder);
  for (int i = 0; i < machines.size(); ++i)
    if (machines[i].id() == m.id()) {
      if (machines[i].folder != m.folder)
        fail("A different folder already uses this Mac's identity.");
      machines[i] = m;
      select(i);
      saveLibrary();
      return;
    }
  machines << m;
  selected = machines.size() - 1;
  saveLibrary();
  render();
}
void App::addMachine(const QString &folder) {
  registerMachine(Model::readMachine(folder));
}
void App::select(int i) {
  selected = i;
  render();
}
void App::importMachine() {
  auto path = QFileDialog::getExistingDirectory(
      this, "Open a ClassicMac machine folder", Model::documents());
  if (!path.isEmpty())
    addMachine(path);
}
void App::buildHome() {
  auto outer = new QVBoxLayout(body);
  outer->setContentsMargins(12, 12, 12, 12);
  outer->setSpacing(10);
  auto toolbar = new QWidget(body);
  auto tools = new PFlowLayout(toolbar);
  tools->setContentsMargins(0, 0, 0, 0);
  tools->addWidget(button("Library…", [this] { showLibrary(); }, toolbar));
  tools->addWidget(button("New Mac…", [this] { showEditor(true); }, toolbar));
  tools->addWidget(button("Open Mac…", [this] { importMachine(); }, toolbar));
  auto checkUpdatesButton =
      button("Check for Updates…", [this] { checkForUpdates(true); }, toolbar);
  checkUpdatesButton->setObjectName("checkForUpdatesButton");
  tools->addWidget(checkUpdatesButton);
  auto reportButton =
      button("Report a Problem…", [this] { showReportProblem(this); }, toolbar);
  reportButton->setObjectName("reportProblemButton");
  tools->addWidget(reportButton);
  tools->addWidget(button("About…", [this] { showAbout(); }, toolbar));
  outer->addWidget(toolbar);
  home = new QWidget(body);
  auto columns = new QBoxLayout(QBoxLayout::LeftToRight, home);
  homeColumns = columns;
  columns->setContentsMargins(0, 0, 0, 0);
  columns->setSpacing(14);
  auto left = new QWidget(home);
  machineSidebar = left;
  left->setMinimumWidth(210);
  auto l = new QVBoxLayout(left);
  l->setContentsMargins(0, 0, 0, 0);
  l->setSpacing(8);
  machineCount = label("Your Macs", left);
  l->addWidget(machineCount);
  list = new QListWidget(left);
  list->setObjectName("machineList");
  list->setAccessibleName("Your Macs");
  list->setItemDelegate(new MachineDelegate(this));
  list->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
  list->setFrameStyle(QFrame::Box);
  list->setLineWidth(2);
  list->setSpacing(0);
  list->setSelectionMode(QAbstractItemView::SingleSelection);
  list->setMinimumHeight(100);
  l->addWidget(list, 1);
  auto sidebarHelp = label("Double-click a Mac to open it.\nRight-click for more actions.", left, "small", true);
  sidebarHelp->setObjectName("machineListHelp");
  sidebarHelp->ink = 0xff555555;
  l->addWidget(sidebarHelp);
  columns->addWidget(left);
  auto right = new QWidget(home);
  right->setMinimumWidth(240);
  auto panel = new QVBoxLayout(right);
  panel->setContentsMargins(0, 0, 0, 0);
  panel->setSpacing(10);
  preview = new Preview(this);
  auto heading = new QHBoxLayout;
  nameLabel = label("", right);
  statusLabel = label("", right, "small");
  statusLabel->ink = 0xff555555;
  heading->addWidget(nameLabel, 1);
  heading->addWidget(statusLabel);
  panel->addLayout(heading);
  panel->addWidget(preview, 1);
  auto group = new PGroup("About This Mac", right);
  group->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Maximum);
  auto g = new QHBoxLayout(group);
  g->setContentsMargins(12, 23, 12, 12);
  g->setSpacing(12);
  details = label("", group, "small");
  g->addWidget(details, 1);
  auto controls = new QVBoxLayout;
  controls->setSpacing(10);
  infoButton = button("Get Info…", [&] { showEditor(); }, group);
  mediaButton = button("Media…", [&] { showMedia(); }, group);
  controls->addWidget(infoButton);
  controls->addWidget(mediaButton);
  manageButton = button("Manage…", [this] { showMachineActions(); }, group);
  controls->addWidget(manageButton);
  deleteButton = button("Delete…", [this] { performAction([this] { removeSelected(); }); }, group);
  deleteButton->setObjectName("deleteMachineButton");
  controls->addWidget(deleteButton);
  controls->addStretch();
  g->addLayout(controls);
  panel->addWidget(group);
  notice = label("", right, "small", true);
  notice->ink = 0xff555555;
  panel->addWidget(notice);
  auto power = new QHBoxLayout;
  power->setSpacing(12);
  powerButton = button("Power…", [this] {
    if (auto e = currentEngine()) showPowerActions(e);
  }, right);
  power->addWidget(powerButton);
  power->addStretch();
  startButton = button("Start Up", [&] { startSelected(); }, right, true);
  power->addWidget(startButton);
  panel->addLayout(power);
  columns->addWidget(right, 1);
  auto scroller = new QScrollArea(body);
  scroller->setFrameShape(QFrame::NoFrame);
  scroller->setWidgetResizable(true);
  scroller->setWidget(home);
  scroller->setAutoFillBackground(false);
  scroller->viewport()->setAutoFillBackground(false);
  outer->addWidget(scroller, 1);
  list->setContextMenuPolicy(Qt::CustomContextMenu);
  connect(list, &QListWidget::customContextMenuRequested, this, [this](QPoint pos) {
    auto item = list->itemAt(pos);
    if (!item) return;
    list->setCurrentItem(item);
    QMenu menu(this);
    auto add = [&](const QString &text, std::function<void()> action) {
      return menu.addAction(text, this, [action] { performAction(action); });
    };
    add(currentEngine() ? "Show Mac" : "Start Up", [this] { startSelected(); });
    auto info = add("Get Info…", [this] { showEditor(); });
    info->setEnabled(!currentEngine());
    add("Media…", [this] { showMedia(); });
    add("Manage…", [this] { showMachineActions(); });
    auto dup = add("Duplicate…", [this] { duplicateSelected(); });
    dup->setEnabled(!currentEngine());
    if (currentEngine()) add("Power…", [this] { showPowerActions(currentEngine()); });
    menu.addSeparator();
    auto remove = add("Delete Mac…", [this] { removeSelected(); });
    remove->setEnabled(true);
    menu.exec(list->viewport()->mapToGlobal(pos));
  });
  auto shortcut = [this](const char *key, std::function<void()> action) {
    auto s = new QShortcut(QKeySequence(QString::fromLatin1(key)), this);
    connect(s, &QShortcut::activated, this, [action] {
      try { action(); } catch (const std::exception &e) { problem(QApplication::activeWindow(), e.what()); }
    });
  };
  shortcut("Ctrl+L", [this] { showLibrary(); });
  shortcut("Ctrl+N", [this] { showEditor(true); });
  shortcut("Ctrl+O", [this] { importMachine(); });
  shortcut("Ctrl+I", [this] { showEditor(); });
  auto removeShortcut = new QShortcut(QKeySequence(Qt::Key_Delete), list);
  removeShortcut->setContext(Qt::WidgetShortcut);
  connect(removeShortcut, &QShortcut::activated, this, [this] {
    performAction([this] { removeSelected(); });
  });
  connect(list, &QListWidget::currentRowChanged, this, [&](int i) {
    if (i >= 0 && selected != i)
      select(i);
  });
  connect(list, &QListWidget::itemDoubleClicked, this, [&] {
    try {
      startSelected();
    } catch (const std::exception &e) {
      problem(this, e.what());
    }
  });
  reflowHome();
}
void App::reflowHome() {
  if (!homeColumns || !machineSidebar) return;
  const bool compact = body->width() < 660;
  homeColumns->setDirection(compact ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
  machineSidebar->setMinimumWidth(compact ? 0 : 210);
  machineSidebar->setMaximumWidth(compact ? QWIDGETSIZE_MAX : 240);
  machineSidebar->setMaximumHeight(compact ? 130 : QWIDGETSIZE_MAX);
  if (list) list->setMinimumHeight(compact ? 64 : 100);
  if (auto help = machineSidebar->findChild<PLabel *>("machineListHelp"))
    help->setVisible(!compact);
  if (preview) {
    preview->setMinimumHeight(compact ? 100 : 150);
    preview->setMaximumHeight(compact ? 150 : 300);
  }
}
void App::resizeEvent(QResizeEvent *event) {
  PWindow::resizeEvent(event);
  reflowHome();
}
static bool isInstallerDiscSuffix(const QString &suffix) {
  static const QStringList exts = {"iso", "cdr", "toast", "dmg"};
  return exts.contains(suffix.toLower());
}
static bool isGuestDropDiscSuffix(const QString &suffix) {
  static const QStringList exts = {"iso", "cdr", "toast", "dmg", "img"};
  return exts.contains(suffix.toLower());
}
void App::dragEnterEvent(QDragEnterEvent *event) {
  if (event->mimeData() && event->mimeData()->hasUrls()) {
    for (const QUrl &url : event->mimeData()->urls()) {
      if (!url.isLocalFile())
        continue;
      const QFileInfo fi(url.toLocalFile());
      if ((fi.isFile() && isInstallerDiscSuffix(fi.suffix())) ||
          (fi.isDir() && fi.fileName().endsWith(".classic", Qt::CaseInsensitive))) {
        event->acceptProposedAction();
        return;
      }
    }
  }
  event->ignore();
}
void App::dropEvent(QDropEvent *event) {
  if (!event->mimeData() || !event->mimeData()->hasUrls()) {
    event->ignore();
    return;
  }
  for (const QUrl &url : event->mimeData()->urls()) {
    if (!url.isLocalFile())
      continue;
    const QString local = url.toLocalFile();
    const QFileInfo fi(local);
    if (fi.isDir() && fi.fileName().endsWith(".classic", Qt::CaseInsensitive)) {
      event->acceptProposedAction();
      performAction([this, local] { addMachine(local); });
      return;
    }
    if (fi.isFile() && isInstallerDiscSuffix(fi.suffix())) {
      event->acceptProposedAction();
      performAction([this, local] { showEditor(true, local); });
      return;
    }
  }
  event->ignore();
}
void App::render() {
  if (!home)
    return;
  QSignalBlocker block(list);
  while (list->count() > machines.size()) delete list->takeItem(list->count() - 1);
  for (int i = 0; i < machines.size(); ++i) {
    if (i >= list->count()) list->addItem(machines[i].name());
    else list->item(i)->setText(machines[i].name());
  }
  list->viewport()->update();
  list->setCurrentRow(selected);
  machineCount->setText(QString("Your Macs · %1").arg(machines.size()));
  auto m = current();
  auto e = currentEngine();
  nameLabel->setText(m ? m->name() : "ClassicMac");
  statusLabel->setText(e ? (e->forcedStopRequested() ? "Stopping…" :
                            e->stoppingRequested() ? "Shutting down…" :
                            e->paused ? "Paused" : "Running")
                         : m ? "Shut down" : "");
  QString detail;
  if (m) {
    auto c = m->config;
    const QString card = c["graphicsCard"].toString();
    const QString cardLabel =
        card == "atiRadeon"       ? "ATI Radeon"
        : card == "atiRadeon9800" ? "ATI Radeon 9800"
        : card == "atiRadeon7000" ? "ATI Radeon 7000"
                                  : "Standard";
    detail = "Model:     " + modelName(m->family());
    if (m->family() == "powerMacG5") {
      detail += "\nProcessors: " + QString::number(c["cpuCount"].toInt(2)) +
                " × PowerPC 970FX";
    }
    if (m->family() == "pippin") {
      const QString vo = c["pippinVideoOut"].toString("ntsc").toUpper();
      const QString cd = c["cdImagePath"].toString();
      detail += "\nMemory:    " + QString::number(c["ramMB"].toInt()) +
                " MB\nVideo:      " + vo + " (" +
                QString::number(c["width"].toInt()) + " × " +
                QString::number(c["height"].toInt()) + ")\nStorage:    128 KB Save Flash" +
                "\nDisc:        " +
                (cd.isEmpty() ? QStringLiteral("None")
                              : QFileInfo(cd).fileName());
    } else if (m->family() == "compact68k") {
      detail += c["compactModel"] == "mac512k" ? "\nMemory:    512 KB" : "\nMemory:    4 MB";
      detail += c["romDisk"].toBool() ? "\nStartup:     Built-in ROM"
                : QFileInfo::exists(m->folder + "/disk.img") ? "\nStartup:     Hard disk"
                                                               : "\nStartup:     Floppy disk";
      detail += "\nScreen:     512 × 342";
    } else {
      detail += "\nMemory:    " + QString::number(c["ramMB"].toInt()) +
                " MB\nHard disk:  " + QString::number(c["diskSizeGB"].toInt()) +
                " GB\nScreen:     " + QString::number(c["width"].toInt()) + " × " +
                QString::number(c["height"].toInt()) + "\nGraphics:  " +
                cardLabel;
    }
    if (Model::supportsHostSharing() && m->family() != "powerMacOSX" &&
        !Model::retroProfile(m->family()) && m->family() != "powerMac7500" && m->family() != "pippin") {
      const auto shared = c["sharedFolderPath"].toString();
      const auto sharedName = QFileInfo(shared).fileName();
      detail += "\nSharing:    " +
                (shared.isEmpty()
                     ? QString("Off")
                     : (sharedName.isEmpty()
                            ? QDir::toNativeSeparators(shared)
                            : sharedName));
    }
    if (!Model::retroProfile(m->family()) && m->family() != "powerMac7500") {
      const bool printOn = c["printingEnabled"].toBool();
      const QString pName = c["printerName"].toString();
      detail += "\nPrinting:    " +
                (!printOn          ? QString("Off")
                 : pName == "pdf"  ? QString("Save as PDF")
                 : pName.isEmpty() ? QString("System Default")
                                   : pName);
    }
  }
  details->setText(detail);
  infoButton->setEnabled(m && !e);
  mediaButton->setEnabled(m && !Model::retroProfile(m->family()));
  manageButton->setEnabled(m);
  deleteButton->setEnabled(m != nullptr);
  powerButton->setVisible(e != nullptr);
  startButton->setEnabled(m && m->family() != "powerMac7500");
  startButton->setText(e ? (e->paused ? "Resume Mac" : "Show Mac")
                         : "Start Up");
  notice->setText(
      e   ? (e->audioUnavailable
                 ? "Sound is unavailable on this computer. This session is "
                   "running without sound."
                 : "Use Power for shutdown, restart, or a Mac that has stopped responding.")
      : m && Model::retroProfile(m->family()) ? "Choose Start Up to run this machine."
      : m ? "Choose Start Up, or use Media to select an installation CD."
          : "Choose Library for a ready-to-run Mac, New Mac to use your own installation CD, or Open Mac for an existing .classic folder.");
  preview->update();
}
void App::showAbout() {
  static QPointer<PDialog> existing;
  if (existing) {
    existing->show();
    existing->raise();
    existing->activateWindow();
    return;
  }
  PDialog d("About ClassicMac", {540, 420}, this);
  existing = &d;
  auto v = dialogLayout(&d);
  auto header = new QHBoxLayout;
  header->setSpacing(14);
  auto iconLabel = new QLabel(&d);
  iconLabel->setFixedSize(72, 72);
  iconLabel->setPixmap(QPixmap::fromImage(
      QImage(":/app.png").scaled(72, 72, Qt::KeepAspectRatio,
                                 Qt::SmoothTransformation)));
  header->addWidget(iconLabel, 0, Qt::AlignTop);
  auto titleCol = new QVBoxLayout;
  titleCol->setSpacing(4);
  titleCol->addWidget(label("ClassicMac", &d));
  titleCol->addWidget(label("Version " CLASSICMAC_VERSION, &d, "small"));
  titleCol->addWidget(
      label("Emulates 68k and PowerPC Macs, Apple Pippin and x86 PCs.", &d, "regular", true));
  header->addLayout(titleCol, 1);
  v->addLayout(header);
  auto credits = new QGridLayout;
  credits->setHorizontalSpacing(10);
  credits->setVerticalSpacing(4);
  int row = 0;
  for (const auto &item : QList<QPair<QString, QString>>{
           {"Emulation:",
            "QEMU 11 (Power Mac & Quadra), QEMU 10 (G4 Mac OS X), and QEMU 11.1 G5 (Power Mac G5); Copland requires the macOS edition."},
           {"Graphics:",
            "ATI Radeon graphics and Platinum appearance shared with RetroBoot."},
           {"Firmware:", "OpenBIOS; classicvirtio host folder sharing."},
           {"System icons:",
            "Original classic Mac OS artwork © Apple Computer, Inc."},
           {"Mac icons:", "© The Iconfactory, included with permission."}}) {
    auto key = label(item.first, &d, "small");
    credits->addWidget(key, row, 0, Qt::AlignRight | Qt::AlignTop);
    credits->addWidget(label(item.second, &d, "small", true), row, 1);
    ++row;
  }
  credits->setColumnStretch(1, 1);
  v->addLayout(credits);
  v->addWidget(
      label("© 2026 Austin McChord. See Third-Party Notices for licenses.", &d,
            "small", true));
  v->addStretch();
  auto notices = button(
      "Third-Party Notices…",
      [&] {
        QString noticesPath;
        const auto dir = QCoreApplication::applicationDirPath();
        for (const auto &candidate : {
                 dir + "/ThirdPartyNotices.md",
                 dir + "/THIRD_PARTY_NOTICES.md",
                 dir + "/../ThirdPartyNotices.md",
                 dir + "/../share/doc/classicmac/ThirdPartyNotices.md",
                 dir + "/../../THIRD_PARTY_NOTICES.md",
                 dir + "/../../../THIRD_PARTY_NOTICES.md",
             }) {
          if (QFileInfo::exists(candidate)) {
            noticesPath = QFileInfo(candidate).canonicalFilePath();
            break;
          }
        }
        if (noticesPath.isEmpty()) {
          problem(&d,
                  "ThirdPartyNotices.md could not be found next to the application.");
          return;
        }
        if (!QDesktopServices::openUrl(QUrl::fromLocalFile(noticesPath))) {
          QFile file(noticesPath);
          if (file.open(QFile::ReadOnly)) {
            PDialog viewer("Third-Party Notices", {620, 480}, &d);
            auto lv = dialogLayout(&viewer);
            auto textView = new QPlainTextEdit(&viewer);
            textView->setReadOnly(true);
            textView->setPlainText(QString::fromUtf8(file.readAll()));
            lv->addWidget(textView, 1);
            buttonRow(lv,
                      {button("Close", [&] { viewer.done(); }, &viewer, true)});
            viewer.exec();
          } else {
            problem(&d, "Could not open ThirdPartyNotices.md.");
          }
        }
      },
      &d);
  auto exportDiag = button(
      "Export Diagnostics…",
      [&] { showReportProblem(&d); },
      &d);
  exportDiag->setObjectName("aboutExportDiagnostics");
  auto checkUpdates = button(
      "Check for Updates…",
      [&] {
        d.done();
        checkForUpdates(true);
      },
      &d);
  checkUpdates->setObjectName("aboutCheckUpdates");
  buttonRow(v, {notices, exportDiag, checkUpdates,
                button("Close", [&] { d.done(); }, &d, true)});
  d.exec();
}
void App::showReportProblem(QWidget *parent) {
  PDialog d("Report a Problem / Export Diagnostics", {520, 290},
            parent ? parent : this);
  d.setObjectName("reportProblemDialog");
  auto v = dialogLayout(&d);
  v->addWidget(label("Export a privacy-sanitized diagnostic bundle (.zip) to attach to a bug report.",
                     &d, "regular", true));
  v->addWidget(label(
      "Includes: host OS and CPU architecture, ClassicMac version, sanitized "
      "machine config.json files (with home paths, usernames, and printer names "
      "redacted), and recent rotating QEMU session logs (qemu.log / .1 / .2).\n\n"
      "No disk images, personal files, or clipboards are ever included.",
      &d, "small", true));
  auto statusLbl = label("", &d, "small", true);
  statusLbl->ink = 0xff555555;
  v->addWidget(statusLbl);
  v->addStretch();
  auto exportBtn = button(
      "Export Diagnostics…",
      [&] {
        const QString stamp =
            QDateTime::currentDateTime().toString("yyyyMMdd-HHmmss");
        QString defaultDir =
            QStandardPaths::writableLocation(QStandardPaths::DesktopLocation);
        if (defaultDir.isEmpty() || !QDir(defaultDir).exists())
          defaultDir = Model::documents();
        const QString defaultFile =
            defaultDir + QStringLiteral("/ClassicMac-Diagnostics-%1.zip").arg(stamp);
        const QString target = QFileDialog::getSaveFileName(
            &d, "Export ClassicMac Diagnostics", defaultFile,
            "ZIP archives (*.zip)");
        if (target.isEmpty())
          return;
        const QString selId = current() ? current()->id() : QString();
        Diagnostics::exportZip(target, machines, selId);
        statusLbl->setText("Saved diagnostics bundle to:\n" +
                           QDir::toNativeSeparators(target));
      },
      &d, true);
  exportBtn->setObjectName("exportDiagnosticsButton");
  buttonRow(v, {button("Close", [&] { d.done(); }, &d), exportBtn});
  d.exec();
}
void App::takeScreenshot(Engine *e, GuestView *screen) {
  if (!e || !e->running)
    return;
  const QImage frame = e->currentFrame();
  if (frame.isNull()) {
    if (screen)
      screen->showTransientNotice("Screen is not ready for a screenshot yet.");
    return;
  }
  QString dir =
      QStandardPaths::writableLocation(QStandardPaths::DesktopLocation);
  if (dir.isEmpty() || !QDir(dir).exists())
    dir = QStandardPaths::writableLocation(QStandardPaths::PicturesLocation);
  if (dir.isEmpty() || !QDir(dir).exists())
    dir = Model::documents();
  QDir().mkpath(dir);

  QString safeName = Model::sanitizedName(e->machine.name());
  safeName.replace(QRegularExpression("[<>:\"/\\\\|?*]"), "-");
  if (safeName.isEmpty())
    safeName = QStringLiteral("ClassicMac");
  const QString stamp =
      QDateTime::currentDateTime().toString(QStringLiteral("yyyy-MM-dd HH-mm-ss"));
  QString base = QStringLiteral("ClassicMac - %1 - %2").arg(safeName, stamp);
  QString outPath = dir + QLatin1Char('/') + base + QStringLiteral(".png");
  for (int n = 2; QFileInfo::exists(outPath) && n < 1000; ++n) {
    outPath = dir + QLatin1Char('/') + base +
              QStringLiteral("-%1.png").arg(n);
  }
  QSaveFile file(outPath);
  if (!file.open(QFile::WriteOnly) || !frame.save(&file, "PNG") ||
      !file.commit()) {
    fail("Could not save the screenshot.");
  }
  if (screen) {
    screen->showTransientNotice(
        QStringLiteral("Screenshot saved: %1").arg(QFileInfo(outPath).fileName()));
  }
}
static bool copyEntryRecursively(const QString &srcPath, const QString &dstDir,
                                 QString *errorOut) {
  const QFileInfo srcInfo(srcPath);
  if (!srcInfo.exists() || srcInfo.isSymLink()) {
    if (errorOut)
      *errorOut = srcInfo.isSymLink()
                      ? QStringLiteral("Skipped symbolic link: %1").arg(srcInfo.fileName())
                      : QStringLiteral("Dropped item no longer exists.");
    return false;
  }
  const QString srcCanon = srcInfo.canonicalFilePath();
  const QString dstDirCanon = QFileInfo(dstDir).canonicalFilePath();
  if (srcInfo.isDir() && !srcCanon.isEmpty() && !dstDirCanon.isEmpty()) {
#ifdef Q_OS_WIN
    const Qt::CaseSensitivity pathCase = Qt::CaseInsensitive;
#else
    const Qt::CaseSensitivity pathCase = Qt::CaseSensitive;
#endif
    if (dstDirCanon.compare(srcCanon, pathCase) == 0 ||
        dstDirCanon.startsWith(srcCanon + QLatin1Char('/'), pathCase)) {
      if (errorOut)
        *errorOut = QStringLiteral("Cannot copy a folder into itself.");
      return false;
    }
  }
  auto uniqueDstPath = [&](const QString &dir, const QString &name) {
    QString candidate = dir + QLatin1Char('/') + name;
    if (!QFileInfo::exists(candidate))
      return candidate;
    const QFileInfo fi(name);
    const QString stem = srcInfo.isDir() ? name : fi.completeBaseName();
    const QString ext = (!srcInfo.isDir() && !fi.suffix().isEmpty())
                            ? (QLatin1Char('.') + fi.suffix())
                            : QString();
    for (int n = 2; n < 10000; ++n) {
      candidate = dir + QLatin1Char('/') +
                  QStringLiteral("%1 (%2)%3").arg(stem).arg(n).arg(ext);
      if (!QFileInfo::exists(candidate))
        return candidate;
    }
    return candidate;
  };
  const QString dstPath = uniqueDstPath(dstDir, srcInfo.fileName());
  if (srcInfo.isFile()) {
    if (!QFile::copy(srcPath, dstPath)) {
      if (errorOut)
        *errorOut = QStringLiteral("Could not copy %1.").arg(srcInfo.fileName());
      return false;
    }
    return true;
  }
  if (srcInfo.isDir()) {
    if (!QDir().mkpath(dstPath)) {
      if (errorOut)
        *errorOut =
            QStringLiteral("Could not create folder %1.").arg(srcInfo.fileName());
      return false;
    }
    QDirIterator it(srcPath, QDir::AllEntries | QDir::NoDotAndDotDot,
                    QDirIterator::Subdirectories);
    const QString srcClean = QDir::cleanPath(srcPath);
    while (it.hasNext()) {
      it.next();
      const QFileInfo info = it.fileInfo();
      if (info.isSymLink())
        continue;
      const QString rel =
          QDir(srcClean).relativeFilePath(info.absoluteFilePath());
      const QString target = dstPath + QLatin1Char('/') + rel;
      if (info.isDir()) {
        if (!QDir().mkpath(target))
          return false;
      } else if (info.isFile()) {
        QDir().mkpath(QFileInfo(target).absolutePath());
        if (!QFile::copy(info.absoluteFilePath(), target)) {
          if (errorOut)
            *errorOut = QStringLiteral("Could not copy %1.").arg(rel);
          return false;
        }
      }
    }
    return true;
  }
  return false;
}
void App::handleGuestDrop(Engine *e, PWindow *guestWin, GuestView *screen,
                          const QStringList &paths) {
  if (!e || !e->running || paths.isEmpty())
    return;
  QWidget *parentWin = guestWin ? static_cast<QWidget *>(guestWin)
                                : static_cast<QWidget *>(this);
  const QString sharedDir = e->machine.config["sharedFolderPath"].toString();
  const bool sharingActive =
      !sharedDir.isEmpty() && QFileInfo(sharedDir).isDir() &&
      e->machine.family() != QLatin1String("powerMacOSX") &&
      e->machine.family() != QLatin1String("pippin");

  auto copyAsyncToShared = [this, sharedDir, screen = QPointer<GuestView>(screen),
                            parentWin = QPointer<QWidget>(parentWin)](
                               const QStringList &items) {
    if (screen)
      screen->showTransientNotice(
          QStringLiteral("Copying %1 item(s) to Shared Folder…").arg(items.size()),
          10000);
    QFuture<QString> fut = QtConcurrent::run([items, sharedDir]() -> QString {
      for (const QString &p : items) {
        QString err;
        if (!copyEntryRecursively(p, sharedDir, &err))
          return err.isEmpty() ? QStringLiteral("Failed to copy dropped files.")
                               : err;
      }
      return {};
    });
    auto *watcher = new QFutureWatcher<QString>(this);
    connect(watcher, &QFutureWatcher<QString>::finished, this,
            [watcher, screen, parentWin, count = items.size()] {
              const QString err = watcher->result();
              watcher->deleteLater();
              if (!err.isEmpty()) {
                if (screen)
                  screen->showTransientNotice(err, 4500);
                else if (parentWin)
                  problem(parentWin, err);
              } else if (screen) {
                screen->showTransientNotice(
                    count == 1
                        ? QStringLiteral("Copied 1 item to Shared Folder.")
                        : QStringLiteral("Copied %1 items to Shared Folder.")
                              .arg(count),
                    4000);
              }
            });
    watcher->setFuture(fut);
  };

  if (paths.size() == 1) {
    const QFileInfo fi(paths.first());
    if (fi.isFile() && isGuestDropDiscSuffix(fi.suffix())) {
      bool canOptical = false;
      try {
        const auto media = e->queryMedia();
        canOptical = media.contains(QStringLiteral("cd0")) &&
                     media[QStringLiteral("cd0")].removable;
      } catch (...) {
      }
      const bool canUsb =
          e->supportsUsbTransferDisk() && e->usbTransferDiskPath.isEmpty() &&
          (fi.suffix().compare(QLatin1String("img"), Qt::CaseInsensitive) == 0 ||
           fi.suffix().compare(QLatin1String("dmg"), Qt::CaseInsensitive) == 0);
      if (canOptical || sharingActive || canUsb) {
        PDialog dlg("Dropped Disk Image", {470, 220}, parentWin);
        dlg.setObjectName("guestDropDiscDialog");
        auto lv = dialogLayout(&dlg);
        lv->addWidget(label(
            QStringLiteral("What would you like to do with “%1”?")
                .arg(fi.fileName()),
            &dlg, "regular", true));
        if (!sharingActive) {
          auto note = label(
              "Enable a Shared Folder in Get Info → Sharing & Storage to copy files directly into this Mac.",
              &dlg, "small", true);
          note->ink = 0xff555555;
          lv->addWidget(note);
        }
        lv->addStretch();
        int choice = 0; // 1=optical, 2=shared, 3=usb
        QList<QWidget *> btns;
        btns << button("Cancel", [&] { dlg.done(0); }, &dlg);
        if (sharingActive) {
          btns << button("Copy to Shared Folder", [&] {
            choice = 2;
            dlg.done(2);
          }, &dlg);
        }
        if (canUsb) {
          btns << button("Attach USB Disk", [&] {
            choice = 3;
            dlg.done(3);
          }, &dlg);
        }
        if (canOptical) {
          btns << button("Insert into Optical Drive", [&] {
            choice = 1;
            dlg.done(1);
          }, &dlg, true);
        }
        buttonRow(lv, btns);
        dlg.exec();
        if (choice == 1) {
          bool needsForce = false;
          e->insertMedia(QStringLiteral("cd0"), paths.first(), false, &needsForce);
          if (needsForce) {
            if (!question(parentWin, "Disc in Use",
                          "Mac OS is using the current disc. Force replace it with “" +
                              fi.fileName() + "”?",
                          "Force Replace"))
              return;
            e->insertMedia(QStringLiteral("cd0"), paths.first(), true, nullptr);
          }
          if (screen) {
            screen->showTransientNotice(
                QStringLiteral("Inserted %1 into optical drive.").arg(fi.fileName()));
          }
        } else if (choice == 2) {
          copyAsyncToShared(paths);
        } else if (choice == 3) {
          e->attachUsbTransferDisk(paths.first());
          if (screen) {
            screen->showTransientNotice(
                QStringLiteral("Attached USB transfer disk: %1").arg(fi.fileName()));
          }
        }
        return;
      }
    }
  }

  if (sharingActive) {
    copyAsyncToShared(paths);
    return;
  }

  PDialog info("File Transfer Not Enabled", {480, 210}, parentWin);
  auto iv = dialogLayout(&info);
  const QString hint =
      e->machine.family() == QLatin1String("powerMacOSX")
          ? QStringLiteral(
                "Shared Folders are not available on Power Mac G4 Mac OS X.\n\n"
                "To move files into this running Mac, open Media… and attach a "
                "hot-plug USB Transfer Disk.")
          : QStringLiteral(
                "No Shared Folder is configured for this Mac.\n\n"
                "Shut down this Mac and choose a folder in Get Info → Sharing & "
                "Storage (or open Media… to attach a hot-plug USB Transfer Disk "
                "on Power Mac G4/G5).");
  iv->addWidget(label(hint, &info, "regular", true));
  iv->addStretch();
  buttonRow(iv, {button("OK", [&] { info.done(); }, &info, true)});
  info.exec();
}

void App::checkForUpdates(bool manual) {
  static bool checkInProgress = false;
  if (checkInProgress)
    return;
  checkInProgress = true;
  auto settings = Updater::loadSettings();
  settings.lastUpdateCheckUtc =
      QDateTime::currentDateTimeUtc().toString(Qt::ISODate);
  try {
    Updater::saveSettings(settings);
  } catch (const std::exception &) {
  }

  struct CheckResult {
    std::optional<Updater::ReleaseInfo> release;
    QString error;
  };

  if (!manual) {
    auto *watcher = new QFutureWatcher<CheckResult>(this);
    connect(watcher, &QFutureWatcher<CheckResult>::finished, this,
            [this, watcher, guard = QPointer<App>(this)] {
              checkInProgress = false;
              const auto res = watcher->result();
              watcher->deleteLater();
              if (!guard || !res.error.isEmpty() || !res.release)
                return;
              const auto curSettings = Updater::loadSettings();
              if (res.release->version == curSettings.skippedUpdateVersion)
                return;
              if (QApplication::activeModalWidget() || settingUp)
                return;
              showUpdateDialog(*res.release, false);
            });
    watcher->setFuture(QtConcurrent::run([]() -> CheckResult {
      try {
        std::atomic_bool cancel = false;
        return {Updater::checkLatest(cancel), {}};
      } catch (const std::exception &e) {
        return {std::nullopt, QString::fromUtf8(e.what())};
      } catch (...) {
        return {std::nullopt, QStringLiteral("Update check failed.")};
      }
    }));
    return;
  }

  PDialog waitDlg("Software Update", {460, 170}, this);
  waitDlg.setObjectName("updateCheckDialog");
  auto lv = dialogLayout(&waitDlg);
  lv->addWidget(label("Checking for updates…", &waitDlg, "regular", true));
  auto bar = new PProgress(&waitDlg);
  bar->setValue(-1);
  lv->addWidget(bar);
  lv->addStretch();
  std::atomic_bool cancel = false;
  bool finished = false;
  auto cancelBtn = button("Cancel", [&] { cancel = true; }, &waitDlg);
  buttonRow(lv, {cancelBtn});
  waitDlg.canClose = [&] {
    if (!finished)
      cancel = true;
    return finished;
  };
  QFutureWatcher<CheckResult> watcher;
  connect(&watcher, &QFutureWatcher<CheckResult>::finished, &waitDlg, [&] {
    finished = true;
    waitDlg.done();
  });
  auto future = QtConcurrent::run([&cancel]() -> CheckResult {
    try {
      return {Updater::checkLatest(cancel), {}};
    } catch (const std::exception &e) {
      return {std::nullopt, QString::fromUtf8(e.what())};
    } catch (...) {
      return {std::nullopt, QStringLiteral("Could not check for updates.")};
    }
  });
  watcher.setFuture(future);
  waitDlg.exec();
  if (!finished) {
    cancel = true;
    future.waitForFinished();
  }
  checkInProgress = false;
  const CheckResult res = future.result();
  if (cancel)
    return;
  if (!res.error.isEmpty()) {
    problem(this, res.error);
    return;
  }
  if (!res.release) {
    PDialog upToDate("Software Update", {460, 180}, this);
    upToDate.setObjectName("upToDateDialog");
    auto uv = dialogLayout(&upToDate);
    uv->addWidget(label("ClassicMac is up to date", &upToDate));
    uv->addWidget(label(
        "ClassicMac " CLASSICMAC_VERSION " is currently the newest version available.",
        &upToDate, "regular", true));
    uv->addStretch();
    buttonRow(uv, {button("OK", [&] { upToDate.done(); }, &upToDate, true)});
    upToDate.exec();
    return;
  }
  showUpdateDialog(*res.release, true);
}

void App::showUpdateDialog(const Updater::ReleaseInfo &info, bool manual) {
  PDialog d("Software Update", {540, info.notes.isEmpty() ? 270 : 420}, this);
  d.setObjectName("updateAvailableDialog");
  auto v = dialogLayout(&d);
  v->addWidget(label("ClassicMac " + info.version + " is available", &d));
  v->addWidget(label(
      "You are currently running version " CLASSICMAC_VERSION ".",
      &d, "small", true));
  if (!info.notes.isEmpty()) {
    auto notesView = new QPlainTextEdit(&d);
    notesView->setReadOnly(true);
    notesView->setFrameShape(QFrame::Box);
    notesView->setLineWidth(2);
    QFont bitmapFont("RetroBoot Regular");
    bitmapFont.setPixelSize(12);
    bitmapFont.setStyleStrategy(QFont::NoAntialias);
    notesView->setFont(bitmapFont);
    notesView->setPlainText(info.notes);
    v->addWidget(notesView, 1);
  } else {
    v->addStretch();
  }
  auto settings = Updater::loadSettings();
  auto autoCheck = new PButton("Automatically check for updates", &d);
  autoCheck->toggleButton = true;
  autoCheck->setCheckable(true);
  autoCheck->setChecked(settings.autoCheckUpdates);
  connect(autoCheck, &PButton::toggled, &d, [&](bool on) {
    auto s = Updater::loadSettings();
    s.autoCheckUpdates = on;
    try {
      Updater::saveSettings(s);
    } catch (const std::exception &) {
    }
  });
  v->addWidget(autoCheck);

  const bool canInPlace = Updater::canInstallInPlace();
  if (canInPlace && !engines.isEmpty())
    v->addWidget(label(
        "Shut down all running Macs before installing this update.",
        &d, "small", true));

  QList<QWidget *> actions;
  if (!manual) {
    auto skipBtn = button(
        "Skip This Version",
        [&] {
          auto s = Updater::loadSettings();
          s.skippedUpdateVersion = info.version;
          try {
            Updater::saveSettings(s);
          } catch (const std::exception &) {
          }
          d.done(0);
        },
        &d);
    skipBtn->setObjectName("skipUpdateButton");
    actions << skipBtn;
  }
  actions << button("Later", [&] { d.done(0); }, &d);
  if (canInPlace) {
    auto installBtn = button(
        "Install Update…",
        [&] {
          if (!engines.isEmpty()) {
            problem(&d, "Shut down all running Macs before installing an update.");
            return;
          }
          d.done(1);
        },
        &d, true);
    installBtn->setObjectName("installUpdateButton");
    actions << installBtn;
  } else {
    auto openBtn = button(
        "Download Page…",
        [&] {
          QDesktopServices::openUrl(QUrl(info.htmlUrl));
          d.done(0);
        },
        &d, true);
    openBtn->setObjectName("downloadUpdatePageButton");
    actions << openBtn;
  }
  buttonRow(v, actions);
  if (d.exec() == 1 && canInPlace) {
    performAction([this, info] { installUpdate(info); });
  }
}

void App::installUpdate(const Updater::ReleaseInfo &info) {
  if (!engines.isEmpty())
    fail("Shut down all running Macs before installing an update.");
  const QString targetPath = Updater::inPlaceTargetPath();
  if (targetPath.isEmpty())
    fail("In-place updates require a packaged AppImage or portable executable.");

  PDialog d("Installing Update", {500, 240}, this);
  d.setObjectName("updateProgressDialog");
  auto v = dialogLayout(&d);
  v->addWidget(label("ClassicMac " + info.version, &d, "system", true));
  auto status = label("Connecting to GitHub…", &d, "regular", true);
  auto bar = new PProgress(&d);
  bar->setValue(-1);
  auto amount = label("", &d, "small", true);
  v->addWidget(status);
  v->addWidget(bar);
  v->addWidget(amount);
  v->addStretch();
  std::atomic_bool cancel = false;
  bool finished = false;
  auto cancelBtn = button("Cancel", [&] {
    cancel = true;
    status->setText("Canceling…");
  }, &d);
  buttonRow(v, {cancelBtn});
  d.canClose = [&] {
    if (!finished)
      cancel = true;
    return finished;
  };

  struct InstallResult {
    QString tempPath;
    QString error;
  };
  QFutureWatcher<InstallResult> watcher;
  auto future = QtConcurrent::run([&]() -> InstallResult {
    try {
      QString lastPhase;
      QElapsedTimer phaseClock;
      phaseClock.start();
      Transfer::Meter meter;
      auto formatBytes = [](qint64 bytes) -> QString {
        if (bytes >= 1048576)
          return QString::number(double(bytes) / 1048576, 'f', 1) + " MB";
        return QString::number(std::max<qint64>(0, bytes) / 1024) + " KB";
      };
      auto progress = [&](QString phase, qint64 complete, qint64 total) {
        if (phase != lastPhase) {
          phaseClock.restart();
          meter.reset(total, complete);
          lastPhase = phase;
        }
        double speedBps = 0.0;
        double etaSec = -1.0;
        meter.update(complete, phaseClock.elapsed() / 1000.0, speedBps, etaSec);
        QString detail = total > 0
                             ? formatBytes(complete) + " of " + formatBytes(total)
                             : formatBytes(complete);
        const QString speedText = Transfer::Meter::formatSpeed(speedBps);
        if (!speedText.isEmpty())
          detail += (detail.isEmpty() ? "" : " · ") + speedText;
        const QString etaText = Transfer::Meter::formatEta(etaSec);
        if (!etaText.isEmpty())
          detail += (detail.isEmpty() ? "" : " · ") + etaText;
        const QString phaseText = phase == "Checking download"
                                      ? "Verifying SHA-256 checksum"
                                      : "Downloading update";
        QMetaObject::invokeMethod(
            &d,
            [=, &cancel] {
              if (cancel)
                return;
              status->setText(
                  phaseText +
                  (total > 0 ? QString("… %1%").arg(complete * 100 / total)
                             : "…"));
              amount->setText(detail);
              bar->setValue(total > 0 ? double(complete) / total : -1);
            },
            Qt::QueuedConnection);
      };
      return {Updater::downloadAndVerify(info, targetPath, cancel, progress), {}};
    } catch (const std::exception &e) {
      return {{}, QString::fromUtf8(e.what())};
    } catch (...) {
      return {{}, QStringLiteral("The update download failed.")};
    }
  });
  QObject::connect(&watcher, &QFutureWatcher<InstallResult>::finished, &d, [&] {
    finished = true;
    d.done();
  });
  watcher.setFuture(future);
  d.exec();
  if (!finished) {
    cancel = true;
    future.waitForFinished();
  }
  const InstallResult res = future.result();
  if (cancel)
    return;
  if (!res.error.isEmpty())
    fail(res.error);
  if (!engines.isEmpty()) {
    QFile::remove(res.tempPath);
    fail("A Mac was started while downloading. Shut down all Macs and try again.");
  }
  Updater::applyVerifiedUpdateAndRestart(res.tempPath, targetPath);
}
PWindow *App::guest(Engine *e, int scaleOverride, bool startFullScreen) {
  if (guests.contains(e->machine.id()))
    return guests[e->machine.id()];
  const auto display =
      (isVisible() && this->screen()) ? this->screen() : QGuiApplication::primaryScreen();
  const qreal dpi = display ? display->devicePixelRatio() : devicePixelRatioF();
  QSettings viewSettings(Model::dataDirectory() + "/view.ini", QSettings::IniFormat);
  const auto &config = e->machine.config;
  const QString fam = e->machine.family();
  const bool ppc = fam == "powerMacG4";
  const bool align8 =
      ppc || fam == "powerMacOSX" || fam == "powerMacG5";
  const bool g5BootCD = config["bootFromCD"].toBool();
  const QString g5Card =
      g5BootCD ? QStringLiteral("standard") : config["graphicsCard"].toString();
  QString g57000Rom;
  if (fam == "powerMacG5" && g5Card == "atiRadeon7000") {
    g57000Rom = Model::resolveG5GraphicsROM(e->machine, g5Card);
    if (g57000Rom.isEmpty())
      g57000Rom = config["g5GraphicsROMPath"].toString();
  }
  const bool g5Follows = g5Card != "atiRadeon7000" || g57000Rom.isEmpty();
  const bool followsWindow =
      ppc || fam == "powerMacOSX" ||
      (fam == "powerMacG5" && g5Follows) ||
      (fam == "quadra800" && config["useEnhancedFramebuffer"].toBool());
  const QString scaleKey = "display/" + e->machine.id() + "/scale";
  const bool hasScaleOverride = scaleOverride >= 0 && scaleOverride <= 3;
  const int savedScale = hasScaleOverride
                             ? scaleOverride
                             : std::clamp(viewSettings.value(scaleKey, followsWindow ? 0 : 3).toInt(), 0, 3);
  int zoom = savedScale == 1 ? 1 : savedScale == 2 ? 2 : NativeDisplay::preferredZoom(dpi);
  const QSize source(config["width"].toInt(), config["height"].toInt());
  auto contentSizeFor = [&](int factor) {
    if (savedScale == 3)
      return source;
    return QSize(qCeil(source.width() * factor / dpi),
                 qCeil(source.height() * factor / dpi));
  };
  const int chromeW = 13, chromeH = 29;
  while (zoom > 1 && display) {
    const auto cs = contentSizeFor(zoom);
    if (cs.width() + chromeW <= display->availableGeometry().width() - 8 &&
        cs.height() + chromeH + 92 <= display->availableGeometry().height() - 8)
      break;
    --zoom;
  }
  auto w = new PWindow(e->machine.name(),
                       contentSizeFor(zoom) + QSize(chromeW, chromeH + 63),
                       directLaunchMode ? nullptr : this);
  if (directLaunchMode)
    w->setWindowIcon(QIcon(":/app.png"));
  w->contentOnlyFullScreen = true;
  w->canClose = [this, guard = QPointer<Engine>(e)] {
    if (!guard || !guard->running) return true;
    if (directLaunchMode && guard->machine.id() == directLaunchMachineId) {
      QTimer::singleShot(0, this, [this] { requestDirectLaunchStop(false); });
      return false;
    }
    QTimer::singleShot(0, this, [this, guard] {
      if (guard && guard->running) showPowerActions(guard);
    });
    return false;
  };
  w->setMinimumSize(480, 240);
  auto v = new QVBoxLayout(w->body);
  v->setContentsMargins(0, 0, 0, 0);
  v->setSpacing(0);
  auto screen = new GuestView(&e->vnc, w->body);
  screen->helpers = config["classicInputHelpers"].toBool();
  screen->swapAltCommand = config["swapAltCommand"].toBool();
  screen->legacyMouse = config["legacyMouseTracking"].toBool();
  screen->mouseDpi = config["mouseDPI"].toInt();
  screen->isPippin = e->machine.family() == QLatin1String("pippin");
  if (screen->isPippin) {
    screen->setPippinControls(
        Pippin::Controls::fromJson(config["pippinControls"].toObject()));
    screen->onPippinButtons = [guard = QPointer<Engine>(e)](quint32 mask) {
      if (guard && guard->running)
        guard->setPippinButtons(mask);
    };
  }
  screen->followsWindow = followsWindow;
  screen->widthAlignment = align8 ? 8 : 1;
  if (ppc && config["graphicsCard"].toString() == "atiRadeon" && !config["bootFromCD"].toBool()) {
    screen->minimumResolution = {640, 480};
    screen->maximumResolution = {1920, 1440};
  }
  screen->fitWindow = savedScale == 3;
  screen->pixelZoom = savedScale == 1 ? 1 : savedScale == 2 ? 2 : 0;
  v->addWidget(screen, 1);
  auto footer = new QWidget(w->body);
  auto footerLayout = new QVBoxLayout(footer);
  footerLayout->setContentsMargins(0, 6, 0, 0);
  footerLayout->setSpacing(6);
  auto displayRow = new QHBoxLayout;
  displayRow->setContentsMargins(8, 0, 24, 0);
  auto status = label("Starting up…", w, "small");
  status->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
  displayRow->addWidget(status, 1);
  auto scale = new PCombo(w);
  scale->setAccessibleName("Guest display scale");
  scale->addItems({"Sharp Pixels", "1× Pixels", "2× Pixels", "Fit Window"});
  scale->setCurrentIndex(savedScale);
  scale->setFixedWidth(126);
  displayRow->addWidget(scale);
  footerLayout->addLayout(displayRow);
  auto updateDisplayStatus = [guard = QPointer<Engine>(e),
                              screen = QPointer<GuestView>(screen),
                              status = QPointer<PLabel>(status)] {
    if (!guard || !screen || !status) return;
    QString s = guard->vnc.frame.isNull()
                    ? "Starting up…"
                    : QString("%1 × %2")
                          .arg(guard->vnc.frame.width())
                          .arg(guard->vnc.frame.height());
    if (guard->paused)
      s += " · Paused";
    if (guard->muted)
      s += " · Muted";
    if (!screen->followsWindow)
      s += " · Fixed resolution";
    if (!screen->resizeNotice.isEmpty())
      s += " · " + screen->resizeNotice;
    else if (guard->vnc.relative && !guard->paused)
      s += screen->captured ? " · Escape or Ctrl+Alt releases mouse"
                            : " · Click to capture mouse";
    if (status->value != s)
      status->setText(s);
  };
  connect(scale, qOverload<int>(&QComboBox::currentIndexChanged), screen,
          [screen = QPointer<GuestView>(screen), scaleKey, hasScaleOverride](int mode) {
            if (!screen) return;
            screen->fitWindow = mode == 3;
            screen->pixelZoom = mode == 1 ? 1 : mode == 2 ? 2 : 0;
            screen->scheduleResize();
            screen->update();
            if (!hasScaleOverride) {
              QSettings settings(Model::dataDirectory() + "/view.ini",
                                 QSettings::IniFormat);
              settings.setValue(scaleKey, mode);
            }
          });
  connect(screen, &GuestView::displayChanged, w, updateDisplayStatus);
  connect(screen, &GuestView::captureChanged, w, updateDisplayStatus);
  connect(&e->vnc, &VNC::changed, w, updateDisplayStatus);
  auto toolbar = new QWidget(footer);
  auto controls = new PFlowLayout(toolbar);
  auto pause = button(
      "Pause",
      [guard = QPointer<Engine>(e), p = QPointer<PWindow>(w)] {
        if (!guard) return;
        if (guard->paused)
          guard->resume();
        else
          guard->pause();
        if (p)
          p->update();
      },
      w);
  controls->addWidget(pause);
  controls->addWidget(button(
      "Power…",
      [this, guard = QPointer<Engine>(e)] {
        if (guard && guard->running) showPowerActions(guard);
      },
      w));
  auto paste = button(
      "Paste…",
      [this, guard = QPointer<Engine>(e), pw = QPointer<PWindow>(w)] {
        if (guard && guard->running && !guard->paused) showPaste(guard, pw);
      },
      w);
  controls->addWidget(paste);
  controls->addWidget(button(
      "Media…",
      [this, guard = QPointer<Engine>(e), pw = QPointer<PWindow>(w)] {
        if (!guard) return;
        for (int i = 0; i < machines.size(); ++i)
          if (machines[i].id() == guard->machine.id()) { select(i); break; }
        showMedia(pw);
      },
      w));
  auto muteBtn = button(
      "Mute",
      [guard = QPointer<Engine>(e), screen = QPointer<GuestView>(screen)] {
        if (!guard || !guard->running) return;
        guard->toggleMute();
        if (screen)
          screen->showTransientNotice(guard->muted ? "Audio muted"
                                                   : "Audio unmuted");
      },
      w);
  muteBtn->setObjectName("guestMuteButton");
  muteBtn->setEnabled(config["sound"].toBool() && !e->audioUnavailable);
  controls->addWidget(muteBtn);
  auto screenshotBtn = button(
      "Screenshot",
      [this, guard = QPointer<Engine>(e), screen = QPointer<GuestView>(screen)] {
        if (guard && guard->running)
          takeScreenshot(guard, screen);
      },
      w);
  screenshotBtn->setObjectName("guestScreenshotButton");
  controls->addWidget(screenshotBtn);
  if (e->machine.family() == QLatin1String("pippin")) {
    controls->addWidget(button(
        "Controls…",
        [this, guard = QPointer<Engine>(e), pw = QPointer<PWindow>(w)] {
          if (guard) showPippinControls(guard, pw);
        },
        w));
  }
  auto fullScreen = new PButton("Full Screen", w);
  auto syncFullScreen = [pw = QPointer<PWindow>(w),
                         screen = QPointer<GuestView>(screen),
                         fullScreen = QPointer<PButton>(fullScreen),
                         footer = QPointer<QWidget>(footer)] {
    if (!pw || !screen || !fullScreen || !footer) return;
    const bool fs = pw->isFullScreen();
    footer->setVisible(!fs);
    fullScreen->setText(fs ? "Window" : "Full Screen");
    if (!fs)
      screen->hideFullScreenHint();
  };
  auto toggleFullScreen = [pw = QPointer<PWindow>(w),
                           screen = QPointer<GuestView>(screen),
                           syncFullScreen] {
    if (!pw || !screen) return;
    screen->release();
    if (pw->isFullScreen()) {
      screen->hideFullScreenHint();
      pw->showNormal();
    } else {
      pw->showFullScreen();
      screen->showFullScreenHint();
    }
    syncFullScreen();
    screen->setFocus();
  };
  connect(w, &PWindow::windowStateChanged, w, syncFullScreen);
  connect(fullScreen, &PButton::clicked, w, toggleFullScreen);
  connect(screen, &GuestView::toggleFullScreen, w, toggleFullScreen);
  auto shortcut = new QShortcut(QKeySequence("Alt+Return"), w);
  connect(shortcut, &QShortcut::activated, w, toggleFullScreen);
  auto fsShortcut = new QShortcut(QKeySequence("Ctrl+Alt+F"), w);
  connect(fsShortcut, &QShortcut::activated, w, toggleFullScreen);
  auto doScreenshot = [this, guard = QPointer<Engine>(e),
                       screen = QPointer<GuestView>(screen)] {
    if (guard && guard->running)
      performAction([this, guard, screen] { takeScreenshot(guard, screen); });
  };
  auto doToggleMute = [guard = QPointer<Engine>(e),
                       screen = QPointer<GuestView>(screen)] {
    if (!guard || !guard->running)
      return;
    if (!guard->machine.config["sound"].toBool() || guard->audioUnavailable) {
      if (screen)
        screen->showTransientNotice("Sound is disabled for this Mac.");
      return;
    }
    guard->toggleMute();
    if (screen)
      screen->showTransientNotice(guard->muted ? "Audio muted"
                                               : "Audio unmuted");
  };
  connect(screen, &GuestView::screenshotRequested, w, doScreenshot);
  connect(screen, &GuestView::muteToggleRequested, w, doToggleMute);
  connect(screen, &GuestView::filesDropped, w,
          [this, guard = QPointer<Engine>(e), pw = QPointer<PWindow>(w),
           screen = QPointer<GuestView>(screen)](const QStringList &paths) {
            if (guard && guard->running)
              performAction([this, guard, pw, screen, paths] {
                handleGuestDrop(guard, pw, screen, paths);
              });
          });
  auto ssShortcut = new QShortcut(QKeySequence("Ctrl+Shift+S"), w);
  connect(ssShortcut, &QShortcut::activated, w, doScreenshot);
  auto muteShortcut = new QShortcut(QKeySequence("Ctrl+Shift+M"), w);
  connect(muteShortcut, &QShortcut::activated, w, doToggleMute);
  controls->addWidget(fullScreen);
  footerLayout->addWidget(toolbar);
  v->addWidget(footer);
  w->ensurePolished();
  auto measureFooter = [&](int contentW) {
    footerLayout->activate();
    const int fh = footerLayout->hasHeightForWidth()
                       ? footerLayout->heightForWidth(contentW)
                       : footer->sizeHint().height();
    return std::max(fh, 63);
  };
  while (zoom > 1 && display) {
    const auto cs = contentSizeFor(zoom);
    const int fh = measureFooter(cs.width());
    if (cs.width() + chromeW <= display->availableGeometry().width() - 8 &&
        cs.height() + chromeH + fh <= display->availableGeometry().height() - 8)
      break;
    --zoom;
  }
  const auto finalContent = contentSizeFor(zoom);
  const QSize finalSize(finalContent.width() + chromeW,
                        finalContent.height() + chromeH +
                            measureFooter(finalContent.width()));
  w->resize(finalSize);
  w->expanded = finalSize;
  w->fitToScreen();
  guests[e->machine.id()] = w;
  connect(e, &Engine::changed, w,
          [guard = QPointer<Engine>(e), pause, paste, muteBtn,
           screen = QPointer<GuestView>(screen), updateDisplayStatus] {
            if (!guard) return;
            const bool stopping = guard->stoppingRequested();
            pause->setText(guard->paused ? "Resume" : "Pause");
            pause->setEnabled(!stopping);
            paste->setEnabled(!guard->paused && !stopping);
            muteBtn->setText(guard->muted ? "Unmute" : "Mute");
            muteBtn->setEnabled(!stopping &&
                                guard->machine.config["sound"].toBool() &&
                                !guard->audioUnavailable);
            if (screen) {
              bool wasPaused = screen->paused;
              screen->paused = guard->paused;
              if (screen->paused)
                screen->release();
              if (wasPaused && !screen->paused)
                screen->scheduleResize();
            }
            updateDisplayStatus();
          });
  connect(&e->vnc, &VNC::problem, this, [this](QString s) {
    QTimer::singleShot(0, this, [this, s] {
      problem(isVisible() ? static_cast<QWidget *>(this) : nullptr, s);
    });
  });
  if (startFullScreen) {
    footer->setVisible(false);
    fullScreen->setText("Window");
    w->showFullScreen();
    screen->showFullScreenHint();
    w->raise();
    w->activateWindow();
    screen->setFocus();
  }
  const QString machineId = e->machine.id();
  auto previewClock = std::make_shared<QElapsedTimer>();
  connect(&e->vnc, &VNC::changed, this,
          [this, guard = QPointer<Engine>(e), machineId, previewClock] {
            if (!guard) return;
            const bool firstFrame = !livePreviews.contains(machineId);
            if (isUsefulPreview(guard->vnc.frame) &&
                (firstFrame || !previewClock->isValid() ||
                 previewClock->elapsed() > 1000)) {
              previewClock->restart();
              livePreviews[machineId] = guard->vnc.frame.scaled(
                  400, 300, Qt::KeepAspectRatio, Qt::FastTransformation);
            }
            if (auto *cur = current(); cur && cur->id() == machineId)
              preview->update();
          });
  return w;
}
static bool promptVerifiedROMDownload(
    QWidget *parent, const QString &dialogTitle, const QString &subtitle,
    const QString &noticeBody, const QString &connectingLabel,
    const QString &chooseDialogTitle, const QString &chooseFilter,
    const std::function<QString(const QString &)> &validateLocal,
    const std::function<void(const QString &)> &onChosenLocal,
    const std::function<QString(std::atomic_bool &, const Library::Progress &)>
        &performDownload) {
  PDialog d(dialogTitle, {520, 368}, parent);
  auto v = dialogLayout(&d);
  v->addWidget(label(subtitle, &d, "regular", true));
  auto noticeGroup = new PGroup("Copyright & Software License Notice", &d);
  auto noticeBox = new QVBoxLayout(noticeGroup);
  noticeBox->setContentsMargins(12, 24, 12, 10);
  noticeBox->addWidget(label(noticeBody, noticeGroup, "small", true));
  v->addWidget(noticeGroup);
  auto ack = new PButton(
      "I understand the copyright notice and confirm I am responsible for my "
      "right to use this ROM.",
      &d);
  ack->toggleButton = true;
  ack->setCheckable(true);
  v->addWidget(ack);
  auto status = label({}, &d, "small", true);
  status->hide();
  v->addWidget(status);
  auto bar = new PProgress(&d);
  bar->hide();
  v->addWidget(bar);
  v->addStretch();

  bool ready = false;
  bool busy = false;
  std::atomic_bool cancel = false;
  QFutureWatcher<QString> watcher;
  QPointer<PButton> chooseBtn =
      onChosenLocal ? button("Choose File…", nullptr, &d) : nullptr;
  auto cancelBtn = button("Cancel", nullptr, &d);
  auto dlBtn = button("Download ROM", nullptr, &d, true);
  dlBtn->setEnabled(false);

  auto updateButtons = [&] {
    ack->setEnabled(!busy);
    if (chooseBtn)
      chooseBtn->setEnabled(!busy);
    dlBtn->setEnabled(!busy && ack->isChecked());
  };
  QObject::connect(ack, &PButton::toggled, &d, [&](bool) { updateButtons(); });
  if (chooseBtn) {
    QObject::connect(chooseBtn, &PButton::clicked, &d, [&] {
      const QString path =
          QFileDialog::getOpenFileName(&d, chooseDialogTitle, {}, chooseFilter);
      if (path.isEmpty())
        return;
      const QString err = validateLocal ? validateLocal(path) : QString();
      if (!err.isEmpty()) {
        status->setText(err);
        status->show();
        return;
      }
      onChosenLocal(path);
      ready = true;
      d.done();
    });
  }
  QObject::connect(cancelBtn, &PButton::clicked, &d, [&] {
    if (busy)
      cancel = true;
    else
      d.done();
  });
  QObject::connect(dlBtn, &PButton::clicked, &d, [&] {
    if (busy || !ack->isChecked())
      return;
    busy = true;
    cancel = false;
    updateButtons();
    status->setText(connectingLabel);
    status->show();
    bar->setValue(-1);
    bar->show();
    auto progress = [&](QString phase, qint64 complete, qint64 total) {
      QMetaObject::invokeMethod(
          &d,
          [=] {
            if (total > 0 && phase.startsWith("Downloading")) {
              status->setText(
                  QString("%1… (%2%)").arg(phase).arg(complete * 100 / total));
              bar->setValue(double(complete) / total);
            } else {
              status->setText(phase + "…");
              bar->setValue(-1);
            }
          },
          Qt::QueuedConnection);
    };
    watcher.setFuture(QtConcurrent::run([&cancel, progress, performDownload]() -> QString {
      try {
        performDownload(cancel, progress);
        return {};
      } catch (const std::exception &e) {
        return QString::fromUtf8(e.what());
      } catch (...) {
        return QStringLiteral("Download failed.");
      }
    }));
  });
  QObject::connect(&watcher, &QFutureWatcher<QString>::finished, &d, [&] {
    busy = false;
    const QString err = watcher.result();
    if (err.isEmpty()) {
      ready = true;
      d.done();
    } else {
      bar->hide();
      status->setText(err);
      status->show();
      updateButtons();
    }
  });
  d.canClose = [&] {
    if (!busy)
      return true;
    cancel = true;
    return false;
  };
  QList<QWidget *> buttons;
  if (chooseBtn)
    buttons << chooseBtn.data();
  buttons << cancelBtn << dlBtn;
  buttonRow(v, buttons);
  d.exec();
  return ready;
}

static bool promptDownloadG5CardROM(
    QWidget *parent, const QString &card, const QString &machineName,
    std::function<void(const QString &)> onChosenLocal) {
  const QString cardLabel = card == "atiRadeon9800"
                                ? QStringLiteral("ATI Radeon 9800")
                                : QStringLiteral("ATI Radeon 7000");
  const QString subtitle =
      machineName.isEmpty()
          ? QString("Download the verified 128 KB %1 Mac FCode ROM from mcchord.net.")
                .arg(cardLabel)
          : QString("“%1” uses %2, which needs a 128 KB Mac FCode card ROM before starting.")
                .arg(machineName, cardLabel);
  const QString notice = QString(
      "The %1 Mac FCode video ROM (128 KB) is copyrighted firmware originally "
      "distributed by Apple Inc. and ATI Technologies Inc. (AMD).\n\n"
      "ClassicMac does not bundle proprietary video ROMs inside the application. "
      "Clicking Download ROM fetches the verified 128 KB FCode ROM over HTTPS "
      "from mcchord.net and verifies its SHA-256 checksum. You are responsible "
      "for confirming you have the legal right to download and use this firmware.")
      .arg(cardLabel);
  return promptVerifiedROMDownload(
      parent, "Download " + cardLabel + " ROM", subtitle, notice,
      QStringLiteral("Connecting to mcchord.net…"),
      "Choose Apple Mac FCode Card ROM",
      QStringLiteral("ROM images (*.rom *.bin *);;All files (*)"),
      [cardLabel](const QString &path) -> QString {
        const QFileInfo info(path);
        if (!info.isFile() || info.isSymLink() || info.size() <= 0 ||
            info.size() > 1048576) {
          return cardLabel + " ROM files must be valid regular files up to 1 MB.";
        }
        return {};
      },
      std::move(onChosenLocal),
      [card](std::atomic_bool &cancel, const Library::Progress &prog) {
        return Library::downloadG5GraphicsROM(card, cancel, prog);
      });
}

void App::startDirectLaunch(const CLI::LaunchOptions &opts) {
  directLaunchMode = true;
  directLaunchOptions = opts;
  directLaunchStartFullScreen = opts.fullScreen;
  directLaunchStopping = false;

  auto failDirect = [this](const QString &msg) {
    std::fprintf(stderr, "ClassicMac: %s\n", msg.toUtf8().constData());
    if (directLaunchOptions.keepOpen) {
      show();
      render();
      problem(this, msg);
      return;
    }
    bool nonInteractive =
        qEnvironmentVariable("QT_QPA_PLATFORM") == QLatin1String("offscreen");
#ifndef Q_OS_WIN
    if (::isatty(STDERR_FILENO) != 0)
      nonInteractive = true;
#endif
    if (!nonInteractive)
      problem(nullptr, msg);
    qApp->exit(1);
  };

  try {
    CLI::ResolvedMachine resolved = CLI::resolveTargetMachine(opts, machines);
    if (resolved.inLibrary) {
      for (int i = 0; i < machines.size(); ++i) {
        if (machines[i].id() == resolved.machine.id()) {
          selected = i;
          break;
        }
      }
      render();
    }

    QString preparedDisc;
    if (!opts.rawDiscPath.isEmpty()) {
      if (CLI::needsDiscPreparation(opts.rawDiscPath)) {
        preparedDisc = background<QString>(
            nullptr, "Preparing Disc",
            [path = opts.rawDiscPath](std::atomic_bool &cancel,
                                      const Library::Progress &prog) {
              return CLI::prepareDiscImage(path, cancel, prog);
            },
            true);
      } else {
        std::atomic_bool unusedCancel = false;
        preparedDisc = CLI::prepareDiscImage(opts.rawDiscPath, unusedCancel, {});
      }
    }

    // Eagerly validate session overrides before checking ROMs or starting.
    const QJsonObject effectiveCfg =
        CLI::applySessionOverrides(resolved.machine.config, opts, preparedDisc);

    Model::Machine target = resolved.machine;
    if (target.family() == "pippin" &&
        effectiveCfg["pippinROMPath"].toString().isEmpty() &&
        Model::resolvePippinROM(target).isEmpty()) {
      const bool ready = promptVerifiedROMDownload(
          nullptr, QStringLiteral("Download Pippin Boot ROM"),
          QString("“%1” needs a 4 MB Pippin Kinka boot ROM before it can start.")
              .arg(target.name()),
          QStringLiteral(
              "The Apple / Bandai Pippin boot ROM (Kinka 1.3, 1996) is copyrighted "
              "firmware owned by Apple Inc. and Bandai Co., Ltd.\n\n"
              "ClassicMac does not bundle or redistribute Pippin firmware. Clicking "
              "Download ROM fetches the 4 MB ROM directly from the Internet Archive "
              "(archive.org) and verifies its SHA-256 checksum. You are responsible "
              "for confirming you have the legal right to download and use this ROM."),
          QStringLiteral("Connecting to archive.org…"),
          QStringLiteral("Choose a 4 MB Pippin Kinka Boot ROM"),
          QStringLiteral("Pippin ROMs (*.rom *.bin);;All files (*)"),
          [](const QString &path) -> QString {
            const QFileInfo info(path);
            if (!info.isFile() || info.size() != 4194304)
              return QStringLiteral("Pippin boot ROMs must be exactly 4 MB (4,194,304 bytes).");
            return {};
          },
          [&](const QString &path) {
            auto updated = target.config;
            updated["pippinROMPath"] = path;
            Model::writeJSON(target.folder + "/config.json", updated);
            target.config = updated;
          },
          [](std::atomic_bool &cancel, const Library::Progress &prog) {
            return Library::downloadPippinROM(cancel, prog);
          });
      if (!ready) {
        if (directLaunchOptions.keepOpen) {
          show();
          render();
        } else {
          qApp->exit(1);
        }
        return;
      }
    }
    if (target.family() == "powerMacG5" && !effectiveCfg["bootFromCD"].toBool()) {
      const QString card = effectiveCfg["graphicsCard"].toString();
      if ((card == "atiRadeon9800" || card == "atiRadeon7000") &&
          Model::resolveG5GraphicsROM(target, card).isEmpty()) {
        const bool ready = promptDownloadG5CardROM(
            nullptr, card, target.name(), [&](const QString &path) {
              auto updated = target.config;
              updated["g5GraphicsROMPath"] = path;
              Model::writeJSON(target.folder + "/config.json", updated);
              target.config = updated;
            });
        if (!ready) {
          if (directLaunchOptions.keepOpen) {
            show();
            render();
          } else {
            qApp->exit(1);
          }
          return;
        }
      }
    }

    directLaunchMachineId = target.id();
    directLaunchOverlay = [opts, preparedDisc](QJsonObject &cfg) {
      cfg = CLI::applySessionOverrides(cfg, opts, preparedDisc);
    };
    launchDirectMachine(target, directLaunchStartFullScreen);
  } catch (const std::exception &e) {
    failDirect(QString::fromUtf8(e.what()));
  }
}

void App::launchDirectMachine(const Model::Machine &target,
                              bool startFullScreen) {
  const QString id = target.id();
  auto *e = new Engine(target, this);
  e->configOverlay = directLaunchOverlay;
  e->ephemeralOverrides = true;
  engines[id] = e;
  connect(e, &Engine::changed, this, &App::render);
  connect(e, &Engine::exited, this,
          [this, id, target, guard = QPointer<Engine>(e)](bool restart,
                                                          QString error) {
            QImage finalPreview;
            QString machineFolder;
            if (guard) {
              machineFolder = guard->machine.folder;
              if (isUsefulPreview(guard->vnc.frame))
                finalPreview = guard->vnc.frame.scaled(
                    400, 300, Qt::KeepAspectRatio, Qt::FastTransformation);
            }
            if (finalPreview.isNull())
              finalPreview = livePreviews.take(id);
            else
              livePreviews.remove(id);
            if (!finalPreview.isNull() && !machineFolder.isEmpty() &&
                QDir(machineFolder).exists()) {
              QSaveFile file(machineFolder + "/preview.png");
              if (file.open(QFile::WriteOnly) && finalPreview.save(&file, "PNG"))
                file.commit();
            }
            engines.remove(id);
            bool wasFullScreen = directLaunchStartFullScreen;
            if (auto w = guests.take(id)) {
              wasFullScreen = w->isFullScreen();
              w->hide();
              w->deleteLater();
            }
            if (guard)
              guard->deleteLater();
            render();
            if (restart) {
              QTimer::singleShot(0, this, [this, target, wasFullScreen] {
                try {
                  launchDirectMachine(target, wasFullScreen);
                } catch (const std::exception &err) {
                  const QString msg = QString::fromUtf8(err.what());
                  std::fprintf(stderr, "ClassicMac: %s\n", msg.toUtf8().constData());
                  if (directLaunchOptions.keepOpen) {
                    show();
                    problem(this, msg);
                  } else {
                    problem(nullptr, msg);
                    qApp->exit(1);
                  }
                }
              });
              return;
            }
            directLaunchStopping = false;
            if (!directLaunchOptions.keepOpen) {
              if (!error.isEmpty()) {
                std::fprintf(stderr, "ClassicMac: %s\n",
                             error.toUtf8().constData());
                problem(nullptr, error);
                qApp->exit(1);
              } else {
                qApp->exit(0);
              }
              return;
            }
            show();
            render();
            if (!error.isEmpty())
              problem(this, error);
          });
  try {
    e->start();
  } catch (...) {
    engines.remove(id);
    e->deleteLater();
    render();
    throw;
  }
  auto w = guest(e, directLaunchOptions.scaleMode, startFullScreen);
  if (!startFullScreen) {
    w->show();
    w->raise();
    w->activateWindow();
  }
  render();
}

void App::requestDirectLaunchStop(bool force) {
  auto *e = engines.value(directLaunchMachineId);
  if (!e || !e->running) {
    if (!directLaunchOptions.keepOpen)
      qApp->exit(0);
    return;
  }
  const bool shouldForce =
      force || directLaunchOptions.forceExit || directLaunchStopping;
  directLaunchStopping = true;
  if (shouldForce) {
    e->forceOff();
    return;
  }
  try {
    e->shutdown(false);
  } catch (...) {
    e->forceOff();
  }
  if (e->machine.family() != QLatin1String("pippin")) {
    QPointer<Engine> guard(e);
    QTimer::singleShot(15000, this, [guard] {
      if (guard && guard->running && !guard->forcedStopRequested())
        guard->forceOff();
    });
  }
}

void App::startSelected() {
  auto m = current();
  if (!m)
    return;
  auto e = currentEngine();
  if (e) {
    if (e->paused)
      e->resume();
    auto w = guest(e);
    w->show();
    w->raise();
    w->activateWindow();
    return;
  }
  if (m->family() == "pippin" && Model::resolvePippinROM(*m).isEmpty()) {
    const bool ready = promptVerifiedROMDownload(
        this, QStringLiteral("Download Pippin Boot ROM"),
        QString("“%1” needs a 4 MB Pippin Kinka boot ROM before it can start.")
            .arg(m->name()),
        QStringLiteral(
            "The Apple / Bandai Pippin boot ROM (Kinka 1.3, 1996) is copyrighted "
            "firmware owned by Apple Inc. and Bandai Co., Ltd.\n\n"
            "ClassicMac does not bundle or redistribute Pippin firmware. Clicking "
            "Download ROM fetches the 4 MB ROM directly from the Internet Archive "
            "(archive.org) and verifies its SHA-256 checksum. You are responsible "
            "for confirming you have the legal right to download and use this ROM."),
        QStringLiteral("Connecting to archive.org…"),
        QStringLiteral("Choose a 4 MB Pippin Kinka Boot ROM"),
        QStringLiteral("Pippin ROMs (*.rom *.bin);;All files (*)"),
        [](const QString &path) -> QString {
          const QFileInfo info(path);
          if (!info.isFile() || info.size() != 4194304)
            return QStringLiteral("Pippin boot ROMs must be exactly 4 MB (4,194,304 bytes).");
          return {};
        },
        [&](const QString &path) {
          auto updated = m->config;
          updated["pippinROMPath"] = path;
          Model::writeJSON(m->folder + "/config.json", updated);
          m->config = updated;
        },
        [](std::atomic_bool &cancel, const Library::Progress &prog) {
          return Library::downloadPippinROM(cancel, prog);
        });
    if (!ready)
      return;
  }
  if (m->family() == "powerMacG5" && !m->config["bootFromCD"].toBool()) {
    const QString card = m->config["graphicsCard"].toString();
    if ((card == "atiRadeon9800" || card == "atiRadeon7000") &&
        Model::resolveG5GraphicsROM(*m, card).isEmpty()) {
      const bool ready = promptDownloadG5CardROM(
          this, card, m->name(), [&](const QString &path) {
            auto updated = m->config;
            updated["g5GraphicsROMPath"] = path;
            Model::writeJSON(m->folder + "/config.json", updated);
            m->config = updated;
          });
      if (!ready)
        return;
    }
  }
  auto id = m->id();
  e = new Engine(*m, this);
  engines[id] = e;
  connect(e, &Engine::changed, this, &App::render);
  connect(e, &Engine::exited, this,
          [this, id, guard = QPointer<Engine>(e)](bool restart, QString error) {
    QImage finalPreview;
    QString machineFolder;
    if (guard) {
      machineFolder = guard->machine.folder;
      if (isUsefulPreview(guard->vnc.frame))
        finalPreview = guard->vnc.frame.scaled(
            400, 300, Qt::KeepAspectRatio, Qt::FastTransformation);
      for (auto &machine : machines)
        if (machine.id() == id) {
          machine.config = guard->machine.config;
          break;
        }
    }
    if (finalPreview.isNull())
      finalPreview = livePreviews.take(id);
    else
      livePreviews.remove(id);
    if (!finalPreview.isNull() && !machineFolder.isEmpty() &&
        QDir(machineFolder).exists()) {
      QSaveFile file(machineFolder + "/preview.png");
      if (file.open(QFile::WriteOnly) && finalPreview.save(&file, "PNG"))
        file.commit();
    }
    engines.remove(id);
    if (auto w = guests.take(id)) {
      w->hide();
      w->deleteLater();
    }
    if (guard)
      guard->deleteLater();
    render();
    if (!error.isEmpty())
      problem(this, error);
    if (restart)
      QTimer::singleShot(0, this, [this, id] {
        for (int i = 0; i < machines.size(); ++i)
          if (machines[i].id() == id) {
            select(i);
            try {
              startSelected();
            } catch (const std::exception &e) {
              problem(this, e.what());
            }
            break;
          }
      });
  });
  try {
    e->start();
  } catch (...) {
    engines.remove(id);
    e->deleteLater();
    render();
    throw;
  }
  auto w = guest(e);
  w->show();
  w->raise();
  w->activateWindow();
  render();
}
void App::settingsSaved(QJsonObject c) {
  auto m = current();
  if (!m || currentEngine())
    fail("Shut down this Mac before changing its settings.");
  if (c["id"].toString() != m->id())
    fail("The selected Mac changed. Close this window and select the Mac again before saving.");
  c = Model::validate(c);
  Model::writeJSON(m->folder + "/config.json", c);
  m->config = c;
  render();
}
class PlatinumDivider : public QWidget {
public:
  explicit PlatinumDivider(QWidget *parent = nullptr) : QWidget(parent) {
    setFixedHeight(2);
    setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
  }
protected:
  void paintEvent(QPaintEvent *) override {
    QPainter p(this);
    p.fillRect(0, 0, width(), 1, QColor(0xff888888));
    p.fillRect(0, 1, width(), 1, QColor(0xffffffff));
  }
};
struct PortForwardRule {
  QString protocol = QStringLiteral("tcp");
  QString hostAddress = QStringLiteral("127.0.0.1");
  int hostPort = 0;
  int guestPort = 0;
  QString label;
  QString effectiveHost() const {
    const QString h = hostAddress.trimmed();
    return h.isEmpty() ? QStringLiteral("127.0.0.1") : h;
  }
  QString normalizedProto() const {
    return protocol.toLower() == QLatin1String("udp") ? QStringLiteral("udp")
                                                        : QStringLiteral("tcp");
  }
};
static QString validatePortForwards(const QList<PortForwardRule> &rules) {
  QSet<QString> seen;
  for (const auto &r : rules) {
    const QString proto = r.normalizedProto();
    if (r.hostPort < 1 || r.hostPort > 65535 || r.guestPort < 1 ||
        r.guestPort > 65535)
      return QStringLiteral("Port forward ports must be between 1 and 65535.");
    const QString ha = r.effectiveHost();
    QHostAddress addr(ha);
    if (addr.isNull() || addr.protocol() != QAbstractSocket::IPv4Protocol)
      return QStringLiteral("Host bind address \"%1\" is not a valid IPv4 address.")
          .arg(ha);
    const QString key = QString("%1:%2:%3").arg(proto, ha).arg(r.hostPort);
    if (seen.contains(key))
      return QStringLiteral("Duplicate host port forward for %1.").arg(key);
    seen.insert(key);
  }
  return {};
}
static QString randomUnicastMac(bool quadra) {
  auto *rng = QRandomGenerator::global();
  auto hexByte = [](quint32 v) {
    return QString("%1").arg(v & 0xffu, 2, 16, QLatin1Char('0'));
  };
  if (quadra) {
    return QString("08:00:07:%1:%2:%3")
        .arg(hexByte(rng->generate()), hexByte(rng->generate()),
             hexByte(rng->generate()));
  }
  return QString("52:54:00:%1:%2:%3")
      .arg(hexByte(rng->generate()), hexByte(rng->generate()),
           hexByte(rng->generate()));
}
static QString hardwareSummaryLabel(const Model::Machine &m) {
  const QString f = m.family();
  QString base = Model::retroProfile(f) ? modelName(f)
                 : f == "quadra800"     ? QStringLiteral("Macintosh Quadra 800 · Motorola 68040")
                 : f == "powerMac7500" ? QStringLiteral("Power Mac 7500 · PowerPC 601")
                 : f == "powerMacOSX"  ? QStringLiteral("Power Mac G4 · PowerPC")
                 : f == "powerMacG5"   ? QStringLiteral("Power Mac G5 · PowerPC 970FX")
                 : f == "pippin"       ? QStringLiteral("Apple / Bandai Pippin · PowerPC 603")
                                       : QStringLiteral("Power Mac G4 · PowerPC");
  const QString tplPath = m.folder + QStringLiteral("/template-info.json");
  if (QFileInfo::exists(tplPath)) {
    try {
      const QString osVer =
          Model::readJSON(tplPath).value("osVersion").toString().trimmed();
      if (!osVer.isEmpty())
        base += QStringLiteral(" · ") + osVer;
    } catch (...) {
    }
  }
  return base;
}
void App::showEditor(bool create, const QString &initialCdPath) {
  static QPointer<PDialog> newMacDialog;
  static QMap<QString, QPointer<PDialog>> infoDialogs;
  if (create && newMacDialog) {
    newMacDialog->show();
    newMacDialog->raise();
    newMacDialog->activateWindow();
    return;
  }
  auto m = current();
  if (!create && !m)
    return;
  if (!create) {
    if (auto existing = infoDialogs.value(m->id())) {
      existing->show();
      existing->raise();
      existing->activateWindow();
      return;
    }
    if (currentEngine())
      fail("Shut down this Mac before changing its settings.");
  }
  const QString machineId = m ? m->id() : QString();
  PDialog d(create ? "New Mac" : "Get Info",
            {create ? 590 : 560, create ? 380 : 550}, this);
  if (create)
    newMacDialog = &d;
  else {
    d.setMinimumSize(460, 420);
    infoDialogs[machineId] = &d;
  }
  auto v = dialogLayout(&d);
  auto c = create ? Model::freshConfig("Mac OS 9") : m->config;
  const QString fam = !create ? m->family() : QString();
  const bool osx = !create && Model::isOSXFamily(fam);
  const bool g5 = !create && fam == "powerMacG5";
  const bool osxOnly = !create && fam == "powerMacOSX";
  const bool ppc = !create && fam == "powerMacG4";
  const bool quadra = !create && fam == "quadra800";
  const bool retro = Model::retroProfile(fam);
  const bool fixedProfile = retro || (!create && fam == "powerMac7500");
  const bool isPippin = !create && fam == "pippin";

  auto name = new PEdit(c["name"].toString(), &d);
  name->setAccessibleName("Mac name");
  name->setObjectName("machineName");

  auto family = new PCombo(&d);
  auto capacity = new PCombo(&d);
  auto cpuCombo = new PCombo(&d);
  auto ram = new PEdit(QString::number(c["ramMB"].toInt()), &d);
  ram->setAccessibleName("Memory in megabytes");
  auto resolution = new PCombo(&d);
  resolution->setObjectName("screenSizeCombo");
  auto customBox = new QWidget(&d);
  auto customRow = new QHBoxLayout(customBox);
  customRow->setContentsMargins(0, 0, 0, 0);
  customRow->setSpacing(6);
  auto customW = new PEdit(QString::number(c["width"].toInt()), customBox);
  customW->setAccessibleName("Custom screen width");
  customW->setMaximumWidth(80);
  auto customH = new PEdit(QString::number(c["height"].toInt()), customBox);
  customH->setAccessibleName("Custom screen height");
  customH->setMaximumWidth(80);
  customRow->addWidget(customW);
  customRow->addWidget(label("×", customBox));
  customRow->addWidget(customH);
  customRow->addStretch();
  customBox->hide();
  auto depth = new PCombo(&d);
  depth->setObjectName("colorDepthCombo");
  auto graphics = new PCombo(&d);
  graphics->setObjectName("graphicsCardCombo");
  auto glMode = new PCombo(&d);
  auto pippinVideoCombo = new PCombo(&d);
  QString pippinRomPath = c["pippinROMPath"].toString();
  Pippin::Controls editedPippinControls =
      Pippin::Controls::fromJson(c["pippinControls"].toObject());
  QString g5RomPath = c["g5GraphicsROMPath"].toString();
  QString cdPath;
  QString sharedPath = c["sharedFolderPath"].toString();
  QStringList extraDiskPaths;
  for (const auto &v : c["extraDiskPaths"].toArray()) {
    const QString p = v.toString().trimmed();
    if (!p.isEmpty())
      extraDiskPaths.append(p);
  }
  QList<PortForwardRule> portForwards;
  if (c["networkPortForwards"].isArray()) {
    for (const auto &entry : c["networkPortForwards"].toArray()) {
      const auto obj = entry.toObject();
      PortForwardRule r;
      r.protocol = obj["protocol"].toString("tcp").toLower();
      r.hostAddress = obj["hostAddress"].toString("127.0.0.1");
      r.hostPort = obj["hostPort"].toInt();
      r.guestPort = obj["guestPort"].toInt();
      r.label = obj["label"].toString();
      if (r.hostPort >= 1 && r.guestPort >= 1)
        portForwards.append(r);
    }
  }
  const int minRam = quadra ? 16 : g5 ? 512 : osx ? 256 : isPippin ? 5 : 32;
  const int maxRam = quadra ? 1000 : g5 ? 16384 : osx ? 2048 : isPippin ? 16 : 896;

  auto populateResolutions = [&](bool enhanced, int curW, int curH) {
    QSignalBlocker block(resolution);
    resolution->clear();
    const QStringList presets =
        (quadra && !enhanced)
            ? QStringList{"640x480", "800x600", "1152x870"}
            : QStringList{"640x480", "800x600", "1024x768", "1152x870",
                          "1280x960", "1600x1200", "1920x1080", "Custom…"};
    for (const auto &s : presets)
      resolution->addItem(s);
    const QString cur = QString("%1x%2").arg(curW).arg(curH);
    const int idx = resolution->findText(cur);
    if (idx >= 0 && cur != "Custom…") {
      resolution->setCurrentIndex(idx);
      customBox->hide();
    } else if (quadra && !enhanced) {
      resolution->setCurrentText("800x600");
      customBox->hide();
    } else {
      resolution->setCurrentText("Custom…");
      customW->setText(QString::number(curW));
      customH->setText(QString::number(curH));
      customBox->show();
    }
  };
  auto populateDepths = [&](bool enhanced, int width, int desired) {
    QSignalBlocker block(depth);
    depth->clear();
    QList<int> allowed;
    if (ppc)
      allowed = {16, 32};
    else if (quadra && !enhanced && width >= 1152)
      allowed = {8};
    else
      allowed = {1, 2, 4, 8, 16, 32};
    for (int n : allowed)
      depth->addItem(n == 1    ? "Black & White"
                     : n == 16 ? "Thousands"
                     : n == 32 ? "Millions"
                               : QString::number(1 << n),
                     n);
    int idx = depth->findData(desired);
    if (idx < 0)
      idx = depth->findData(allowed.contains(16) ? 16 : allowed.last());
    if (idx >= 0)
      depth->setCurrentIndex(idx);
  };

  QMap<QString, PButton *> checks;
  PCombo *printerCombo = nullptr;
  PCombo *networkModeCombo = nullptr;
  PCombo *nicModelCombo = nullptr;
  PEdit *networkTargetEdit = nullptr;
  PEdit *networkMacEdit = nullptr;
  PEdit *mouseDpiEdit = nullptr;
  QString lastAutoName = c["name"].toString();
  bool nameEdited = false;
  std::function<void()> rebuildPortForwards;
  std::function<void()> rebuildExtraDisks;
  auto selectedWidth = [&] {
    if (resolution->currentText() == "Custom…")
      return customW->text().toInt();
    return resolution->currentText().section('x', 0, 0).toInt();
  };

  if (create) {
    auto form = new QGridLayout;
    form->setHorizontalSpacing(12);
    form->setVerticalSpacing(10);
    form->addWidget(label("Name:", &d), 0, 0);
    form->addWidget(name, 0, 1);
    cpuCombo->hide();
    glMode->hide();
    pippinVideoCombo->hide();
    ram->hide();
    resolution->hide();
    depth->hide();
    graphics->hide();
    family->addItem("Power Mac G4", "powerMacG4");
    family->addItem("Power Mac G4 — Mac OS X", "powerMacOSX");
    family->addItem("Power Mac G5 — Mac OS X 10.3.9–10.5", "powerMacG5");
    family->addItem("Quadra 800", "quadra800");
    family->addItem("Apple / Bandai Pippin", "pippin");
    for (int n : {1, 2, 4, 8, 16, 32, 64, 120})
      capacity->addItem(QString::number(n) + " GB", n);
    capacity->setCurrentIndex(capacity->findData(32));
    form->addWidget(label("Model:", &d), 1, 0);
    form->addWidget(family, 1, 1);
    auto *diskCaption = label("Hard disk:", &d);
    form->addWidget(diskCaption, 2, 0);
    form->addWidget(capacity, 2, 1);
    auto cdRow = new QHBoxLayout;
    cdRow->setSpacing(6);
    auto cdLabel = label("None (blank hard disk)", &d, "small", true);
    auto isoProbeLabel = label("", &d, "small", true);
    isoProbeLabel->setObjectName("isoProbeSummary");
    isoProbeLabel->ink = 0xff555555;
    isoProbeLabel->hide();
    auto clearCD = button(
        "Clear",
        [&] {
          cdPath.clear();
          cdLabel->setText(family->currentData().toString() == "pippin"
                               ? "None (Insert CD splash)"
                               : "None (blank hard disk)");
          cdLabel->setToolTip({});
          isoProbeLabel->setText({});
          isoProbeLabel->hide();
        },
        &d);
    clearCD->setEnabled(false);
    QString deferredIntelWarning;
    auto applyCdSelection = [&, cdLabel, clearCD, isoProbeLabel](
                                const QString &path, bool deferAlert) {
      if (path.isEmpty())
        return;
      const IsoProbe::Result probe = IsoProbe::inspect(path);
      if (probe.isIntelOnlyOSX) {
        cdPath.clear();
        cdLabel->setText(family->currentData().toString() == "pippin"
                             ? "None (Insert CD splash)"
                             : "None (blank hard disk)");
        cdLabel->setToolTip({});
        clearCD->setEnabled(false);
        isoProbeLabel->ink = 0xff990000;
        isoProbeLabel->setText(probe.warning);
        isoProbeLabel->show();
        if (deferAlert)
          deferredIntelWarning = probe.warning;
        else
          problem(&d, probe.warning);
        return;
      }
      cdPath = path;
      cdLabel->setText(QFileInfo(path).fileName());
      cdLabel->setToolTip(QDir::toNativeSeparators(path));
      clearCD->setEnabled(true);
      if (!probe.suggestedFamily.isEmpty()) {
        const int famIdx = family->findData(probe.suggestedFamily);
        if (famIdx >= 0)
          family->setCurrentIndex(famIdx);
      }
      if (!probe.suggestedName.isEmpty() &&
          (!nameEdited || name->text().trimmed().isEmpty())) {
        lastAutoName = probe.suggestedName;
        name->setText(probe.suggestedName);
        nameEdited = false;
      }
      if (!probe.summary.isEmpty()) {
        isoProbeLabel->ink = 0xff333399;
        isoProbeLabel->setText(probe.summary);
        isoProbeLabel->show();
      } else {
        isoProbeLabel->setText({});
        isoProbeLabel->hide();
      }
    };
    auto chooseCD = button(
        "Choose CD…",
        [&, applyCdSelection] {
          const bool pip = family->currentData().toString() == "pippin";
          auto path = QFileDialog::getOpenFileName(
              &d, pip ? "Choose a Pippin disc image" : "Choose an installation CD image", {},
              pip ? "Pippin discs (*.iso *.bin *.cue *.img *.toast *.cdr)"
                  : "CD images (*.iso *.img *.toast *.cdr *.dmg)");
          if (!path.isEmpty())
            applyCdSelection(path, false);
        },
        &d);
    connect(clearCD, &PButton::clicked, &d,
            [&] { clearCD->setEnabled(!cdPath.isEmpty()); });
    cdRow->addWidget(chooseCD);
    cdRow->addWidget(clearCD);
    cdRow->addWidget(cdLabel, 1);
    form->addWidget(label("Install CD:", &d), 3, 0);
    form->addLayout(cdRow, 3, 1);
    form->addWidget(isoProbeLabel, 4, 1);
    connect(name, &PEdit::textEdited, &d, [&](const QString &) {
      const auto trimmed = name->text().trimmed();
      nameEdited = !trimmed.isEmpty() && trimmed != lastAutoName;
    });
    connect(family, qOverload<int>(&QComboBox::currentIndexChanged), &d,
            [&, diskCaption, cdLabel](int) {
              const auto newFam = family->currentData().toString();
              const bool pip = newFam == "pippin";
              diskCaption->setVisible(!pip);
              capacity->setVisible(!pip);
              if (cdPath.isEmpty())
                cdLabel->setText(pip ? "None (Insert CD splash)" : "None (blank hard disk)");
              const int defaultDisk = newFam == "quadra800" ? 2 : 32;
              const int idx = capacity->findData(defaultDisk);
              if (idx >= 0)
                capacity->setCurrentIndex(idx);
              const QString defName = newFam == "quadra800"    ? "Quadra 800"
                                      : newFam == "powerMacOSX" ? "Mac OS X"
                                      : newFam == "powerMacG5"  ? "Power Mac G5"
                                      : pip                     ? "Apple Pippin"
                                                                : "Mac OS 9";
              if (!nameEdited || name->text().trimmed().isEmpty()) {
                lastAutoName = defName;
                name->setText(defName);
                nameEdited = false;
              }
            });
    if (!initialCdPath.isEmpty()) {
      applyCdSelection(initialCdPath, true);
      if (!deferredIntelWarning.isEmpty()) {
        const QString warnCopy = deferredIntelWarning;
        QTimer::singleShot(0, &d, [&d, warnCopy] { problem(&d, warnCopy); });
      }
    }
    v->addLayout(form);
    v->addWidget(label("This creates a blank Mac. Use Library for a ready-to-run system, "
                       "or choose an installation CD above or in Media later.",
                       &d, "regular", true));
    v->addStretch();
  } else {
    // Get Info: Finder-style header, Show: popup, and stacked panes matching macOS.
    v->setSpacing(8);
    auto *headerRow = new QHBoxLayout;
    headerRow->setContentsMargins(0, 0, 0, 0);
    headerRow->setSpacing(12);
    auto *iconLabel = new QLabel(&d);
    iconLabel->setFixedSize(32, 32);
    iconLabel->setPixmap(
        QPixmap::fromImage(cachedIcon(":/" + iconName(fam) + "-32.png")));
    headerRow->addWidget(iconLabel, 0, Qt::AlignTop);
    auto *titleCol = new QVBoxLayout;
    titleCol->setContentsMargins(0, 0, 0, 0);
    titleCol->setSpacing(4);
    titleCol->addWidget(name);
    auto *summaryLbl = label(hardwareSummaryLabel(*m), &d, "small");
    summaryLbl->ink = 0xff555555;
    titleCol->addWidget(summaryLbl);
    headerRow->addLayout(titleCol, 1);
    v->addLayout(headerRow);

    auto *showRow = new QHBoxLayout;
    showRow->setContentsMargins(0, 0, 0, 0);
    showRow->setSpacing(8);
    showRow->addWidget(label("Show:", &d));
    auto *showCombo = new PCombo(&d);
    showCombo->setObjectName("infoPaneCombo");
    showCombo->setAccessibleName("Show");
    showCombo->setMinimumWidth(190);
    showCombo->setMaximumWidth(230);
    showRow->addWidget(showCombo);
    showRow->addStretch(1);
    v->addLayout(showRow);
    v->addWidget(new PlatinumDivider(&d));

    auto *stack = new QStackedWidget(&d);
    stack->setObjectName("infoPaneStack");
    v->addWidget(stack, 1);

    auto addPane = [&](const QString &key, const QString &title) -> QVBoxLayout * {
      auto *page = new QWidget(stack);
      auto *lay = new QVBoxLayout(page);
      lay->setContentsMargins(0, 2, 0, 0);
      lay->setSpacing(6);
      page->setSizePolicy(QSizePolicy::Expanding,
                          stack->count() == 0 ? QSizePolicy::Preferred
                                              : QSizePolicy::Ignored);
      stack->addWidget(page);
      showCombo->addItem(title, key);
      return lay;
    };
    connect(showCombo, qOverload<int>(&QComboBox::currentIndexChanged), stack,
            &QStackedWidget::setCurrentIndex);
    connect(stack, &QStackedWidget::currentChanged, stack, [stack](int idx) {
      for (int i = 0; i < stack->count(); ++i) {
        if (auto *page = stack->widget(i)) {
          page->setSizePolicy(QSizePolicy::Expanding,
                              i == idx ? QSizePolicy::Preferred
                                       : QSizePolicy::Ignored);
          page->updateGeometry();
        }
      }
      stack->updateGeometry();
    });

    for (auto pair : QList<QPair<QString, QString>>{
             {"toolsCDInserted", "ClassicMac Tools CD"},
             {"useG4CPU", "PowerPC G4 CPU (off for Mac OS 8.5–8.6)"},
             {"useEnhancedFramebuffer", "Enhanced Quadra framebuffer"},
             {"sound", isPippin ? "Play the Pippin's sound" : "Play the Mac's sound"},
             {"networking", "Enable Ethernet networking"},
             {"retroWebProxy", "Retro Web Proxy (HTTPS → HTTP)"},
             {"printingEnabled", "Enable virtual printer (off by default)"},
             {"tabletInput", "Seamless mouse: move in and out freely"},
             {"legacyMouseTracking", "Native classic mouse tracking"},
             {"classicInputHelpers",
              "Right click as Control-click; scroll as arrow keys"},
             {"swapAltCommand", "Swap Alt and Command keys"},
             {"bootFromCD", "Start from inserted CD"},
             {"bootFromFloppy", "Start from inserted floppy"}}) {
      auto *check = new PButton(pair.second, &d);
      check->toggleButton = true;
      check->setCheckable(true);
      check->setChecked(c[pair.first].toBool());
      checks[pair.first] = check;
    }

    // --- Pane 1: General Information ---
    auto *generalLay = addPane("general", "General Information");
    if (isPippin) {
      family->hide();
      capacity->hide();
      cpuCombo->hide();
      resolution->hide();
      depth->hide();
      graphics->hide();
      glMode->hide();
      auto *genGrid = new QGridLayout;
      genGrid->setHorizontalSpacing(10);
      genGrid->setVerticalSpacing(8);
      genGrid->addWidget(label("Memory (MB):", &d), 0, 0, Qt::AlignRight);
      auto *ramRow = new QHBoxLayout;
      ramRow->setSpacing(8);
      ram->setMaximumWidth(90);
      ramRow->addWidget(ram);
      ramRow->addWidget(label("5–16 MB", &d, "small"));
      ramRow->addSpacing(12);
      ramRow->addWidget(label("Save Flash: 128 KB", &d, "small"));
      ramRow->addStretch();
      genGrid->addLayout(ramRow, 0, 1);

      auto *romRow = new QHBoxLayout;
      romRow->setSpacing(6);
      auto *romLabel = label("", &d, "small", true);
      auto *clearRom = button("Use Default", nullptr, &d);
      auto syncPippinRom = [&, romLabel, clearRom] {
        const QString effective = !pippinRomPath.isEmpty()
                                      ? QFileInfo(pippinRomPath).fileName()
                                      : (QFileInfo::exists(Model::pippinROMPath())
                                             ? QStringLiteral("pippin.rom (Shared)")
                                             : QStringLiteral("Not set"));
        romLabel->setText(effective);
        romLabel->setToolTip(QDir::toNativeSeparators(pippinRomPath));
        clearRom->setEnabled(!pippinRomPath.isEmpty());
      };
      connect(clearRom, &PButton::clicked, &d, [&, syncPippinRom] {
        pippinRomPath.clear();
        syncPippinRom();
      });
      auto *chooseRom = button("Choose…", [&, syncPippinRom] {
        const QString path = QFileDialog::getOpenFileName(
            &d, "Choose 4 MB Pippin Kinka Boot ROM", {},
            "Pippin ROMs (*.rom *.bin);;All files (*)");
        if (!path.isEmpty()) {
          if (QFileInfo(path).size() != 4194304)
            fail("Pippin boot ROMs must be exactly 4 MB (4,194,304 bytes).");
          pippinRomPath = path;
          syncPippinRom();
        }
      }, &d);
      syncPippinRom();
      romRow->addWidget(chooseRom);
      romRow->addWidget(clearRom);
      romRow->addWidget(romLabel, 1);
      genGrid->addWidget(label("Boot ROM:", &d), 1, 0, Qt::AlignRight);
      genGrid->addLayout(romRow, 1, 1);
      genGrid->setColumnStretch(1, 1);
      generalLay->addLayout(genGrid);
      generalLay->addWidget(checks["sound"]);
      generalLay->addStretch(1);

      // Unused non-Pippin checks stay hidden.
      for (auto it = checks.begin(); it != checks.end(); ++it)
        if (it.key() != "sound")
          it.value()->hide();
    } else if (fixedProfile) {
      family->hide();
      capacity->hide();
      cpuCombo->hide();
      resolution->hide();
      depth->hide();
      graphics->hide();
      glMode->hide();
      pippinVideoCombo->hide();
      ram->hide();
      if (retro) {
        const auto memory = c["compactModel"] == "mac512k" ? QStringLiteral("512 KB")
            : QString::number(c["ramMB"].toInt()) + " MB";
        generalLay->addWidget(label("Memory: " + memory, &d));
        generalLay->addWidget(checks["sound"]);
      } else {
      generalLay->addWidget(
          label("Memory: 32 MB (tested Copland D11E4 configuration)", &d));
      generalLay->addWidget(
          label(QString("Hard disk: %1 GB").arg(c["diskSizeGB"].toInt()), &d));
      generalLay->addWidget(
          label("Copland requires the macOS edition of ClassicMac.", &d, "small", true));
      }
      generalLay->addStretch(1);
      for (auto it = checks.begin(); it != checks.end(); ++it)
        if (!retro || it.key() != "sound") it.value()->hide();
    } else {
      family->hide();
      capacity->hide();
      pippinVideoCombo->hide();

      auto *genGrid = new QGridLayout;
      genGrid->setHorizontalSpacing(10);
      genGrid->setVerticalSpacing(8);
      int gRow = 0;

      genGrid->addWidget(label("Memory (MB):", &d), gRow, 0, Qt::AlignRight);
      auto *ramRow = new QHBoxLayout;
      ramRow->setSpacing(8);
      ram->setMaximumWidth(90);
      ramRow->addWidget(ram);
      auto *ramRange = label(QString("%1–%2 MB").arg(minRam).arg(maxRam), &d, "small");
      ramRange->ink = 0xff555555;
      ramRow->addWidget(ramRange);
      ramRow->addSpacing(12);
      auto *genDiskLbl =
          label(QString("Hard disk: %1 GB").arg(c["diskSizeGB"].toInt()), &d,
                "small");
      genDiskLbl->setObjectName("generalDiskSizeLabel");
      ramRow->addWidget(genDiskLbl);
      ramRow->addStretch();
      genGrid->addLayout(ramRow, gRow++, 1);

      if (g5) {
        for (int n : {1, 2, 4, 8, 16})
          cpuCombo->addItem(n == 1 ? "1 CPU" : QString("%1 CPUs").arg(n), n);
        cpuCombo->setCurrentIndex(
            std::max(0, cpuCombo->findData(c["cpuCount"].toInt(2))));
        genGrid->addWidget(label("Processors:", &d), gRow, 0, Qt::AlignRight);
        genGrid->addWidget(cpuCombo, gRow++, 1);
      } else {
        cpuCombo->hide();
      }

      if (g5) {
        graphics->addItem("Standard (64 MB VGA)", "standard");
        graphics->addItem("ATI Radeon 9800 (AGP)", "atiRadeon9800");
        graphics->addItem("ATI Radeon 7000 (AGP)", "atiRadeon7000");
      } else {
        graphics->addItem("Standard", "standard");
        graphics->addItem("ATI Radeon (3D acceleration)", "atiRadeon");
      }
      graphics->setAccessibleName("Graphics card");
      graphics->setCurrentIndex(
          std::max(0, graphics->findData(c["graphicsCard"].toString())));
      graphics->setEnabled(ppc || g5);
      if (ppc || g5) {
        genGrid->addWidget(label("Graphics card:", &d), gRow, 0, Qt::AlignRight);
        genGrid->addWidget(graphics, gRow++, 1);
        auto *cardNote = label(
            ppc ? "Standard resizes with the window; ATI Radeon enables OpenGL/RAVE 3D (requires ATI software in Mac OS)."
                : "ATI Radeon 9800/7000 requires a Mac FCode ROM. CD starts use Standard graphics.",
            &d, "small", true);
        cardNote->ink = 0xff555555;
        genGrid->addWidget(cardNote, gRow++, 1);
      } else {
        graphics->hide();
      }

      if (g5) {
        auto *romRow = new QHBoxLayout;
        romRow->setSpacing(6);
        auto *romLabel = label("", &d, "small", true);
        auto *clearRom = button("Clear", nullptr, &d);
        auto syncRom = [&, romLabel, clearRom] {
          const QString card = graphics->currentData().toString();
          QString effective;
          QString tooltip;
          if (!g5RomPath.isEmpty()) {
            effective = QFileInfo(g5RomPath).fileName();
            if (effective.isEmpty())
              effective = QDir::toNativeSeparators(g5RomPath);
            tooltip = QDir::toNativeSeparators(g5RomPath);
          } else if (card == "atiRadeon9800" || card == "atiRadeon7000") {
            Model::Machine probe = m ? *m : Model::Machine{};
            probe.config["graphicsCard"] = card;
            probe.config.remove("g5GraphicsROMPath");
            const QString resolved = Model::resolveG5GraphicsROM(probe, card);
            if (!resolved.isEmpty()) {
              effective = QFileInfo(resolved).fileName() + QStringLiteral(" (Shared)");
              tooltip = QDir::toNativeSeparators(resolved);
            } else {
              effective = QStringLiteral("Not set (Download or Choose)");
            }
          }
          romLabel->setText(effective);
          romLabel->setToolTip(tooltip);
          clearRom->setEnabled(!g5RomPath.isEmpty());
        };
        connect(clearRom, &PButton::clicked, &d, [&, syncRom] {
          g5RomPath.clear();
          syncRom();
        });
        auto *chooseRom = button("Choose…", [&, syncRom] {
          auto path = QFileDialog::getOpenFileName(
              &d, "Choose Apple Mac FCode Card ROM", {},
              "ROM images (*.rom *.bin *);;All files (*)");
          if (!path.isEmpty()) {
            g5RomPath = path;
            syncRom();
          }
        }, &d);
        auto *downloadRom = button("Download…", [&, syncRom] {
          const QString card = graphics->currentData().toString();
          const QString targetName = m ? m->name() : name->text();
          if (promptDownloadG5CardROM(&d, card, targetName, nullptr)) {
            g5RomPath.clear();
            syncRom();
          }
        }, &d);
        romRow->addWidget(chooseRom);
        romRow->addWidget(downloadRom);
        romRow->addWidget(clearRom);
        romRow->addWidget(romLabel, 1);
        auto *romCaption = label("Card ROM:", &d);
        genGrid->addWidget(romCaption, gRow, 0, Qt::AlignRight);
        genGrid->addLayout(romRow, gRow++, 1);

        glMode->addItem("Fast (Host GPU)", "fast");
        glMode->addItem("Exact (Host OpenGL)", "on");
        glMode->addItem("Software", "off");
        glMode->setCurrentIndex(
            std::max(0, glMode->findData(c["g5GraphicsGLMode"].toString("fast"))));
        auto *glCaption = label("3D acceleration:", &d);
        genGrid->addWidget(glCaption, gRow, 0, Qt::AlignRight);
        genGrid->addWidget(glMode, gRow++, 1);

        auto syncG5Graphics = [=] {
          const QString card = graphics->currentData().toString();
          const bool isCard = card == "atiRadeon9800" || card == "atiRadeon7000";
          const bool is9800 = card == "atiRadeon9800";
          romCaption->setVisible(isCard);
          romLabel->setVisible(isCard);
          chooseRom->setVisible(isCard);
          downloadRom->setVisible(isCard);
          clearRom->setVisible(isCard);
          glCaption->setVisible(is9800);
          glMode->setVisible(is9800);
          syncRom();
        };
        syncG5Graphics();
        connect(graphics, qOverload<int>(&QComboBox::currentIndexChanged), &d,
                [=](int) { syncG5Graphics(); });
      } else {
        glMode->hide();
      }
      genGrid->setColumnStretch(1, 1);
      generalLay->addLayout(genGrid);

      generalLay->addWidget(checks["sound"]);
      if (ppc)
        generalLay->addWidget(checks["useG4CPU"]);
      else
        checks["useG4CPU"]->hide();

      if (!osx)
        generalLay->addWidget(checks["classicInputHelpers"]);
      else
        checks["classicInputHelpers"]->hide();

      generalLay->addWidget(checks["tabletInput"]);
      generalLay->addWidget(checks["legacyMouseTracking"]);

      auto *dpiRow = new QHBoxLayout;
      dpiRow->setContentsMargins(20, 0, 0, 0);
      dpiRow->setSpacing(8);
      dpiRow->addWidget(label("Mouse DPI:", &d, "small"));
      mouseDpiEdit = new PEdit(
          c["mouseDPI"].toInt() > 0 ? QString::number(c["mouseDPI"].toInt())
                                     : QString(),
          &d);
      mouseDpiEdit->setObjectName("mouseDpiEdit");
      mouseDpiEdit->setAccessibleName("Mouse DPI");
      mouseDpiEdit->setPlaceholderText("Auto");
      mouseDpiEdit->setMaximumWidth(90);
      mouseDpiEdit->setEnabled(checks["legacyMouseTracking"]->isChecked());
      connect(checks["legacyMouseTracking"], &PButton::toggled, mouseDpiEdit,
              &QWidget::setEnabled);
      dpiRow->addWidget(mouseDpiEdit);
      auto *dpiHint = label("Auto or 100–100000", &d, "small");
      dpiHint->ink = 0xff555555;
      dpiRow->addWidget(dpiHint);
      dpiRow->addStretch();
      generalLay->addLayout(dpiRow);

      generalLay->addWidget(checks["swapAltCommand"]);
      auto *mouseNote = label(
          "Turn off Seamless mouse for relative input (games, or USB Overdrive on Mac OS 8.5–9.2.2). Native classic mouse tracking scales raw host motion using Mouse DPI.",
          &d, "small", true);
      mouseNote->ink = 0xff555555;
      generalLay->addWidget(mouseNote);
      generalLay->addStretch(1);
    }

    // --- Pane 2: Display ---
    auto *displayLay = addPane("display", "Display");
    if (isPippin) {
      pippinVideoCombo->addItem("NTSC (640 × 480)", "ntsc");
      pippinVideoCombo->addItem("PAL (640 × 512)", "pal");
      pippinVideoCombo->addItem("VGA (640 × 480)", "vga");
      pippinVideoCombo->setCurrentIndex(
          std::max(0, pippinVideoCombo->findData(c["pippinVideoOut"].toString("ntsc"))));
      auto *dispGrid = new QGridLayout;
      dispGrid->setHorizontalSpacing(10);
      dispGrid->setVerticalSpacing(8);
      dispGrid->addWidget(label("Video output:", &d), 0, 0, Qt::AlignRight);
      dispGrid->addWidget(pippinVideoCombo, 0, 1);
      dispGrid->setColumnStretch(1, 1);
      displayLay->addLayout(dispGrid);
      displayLay->addStretch(1);
    } else if (fixedProfile) {
      displayLay->addWidget(
          label(retro ? "The guest controls the display mode." : "Copland runs at 640 × 480 with 256 colors.", &d, "regular", true));
      displayLay->addStretch(1);
    } else {
      const bool enhanced = c["useEnhancedFramebuffer"].toBool();
      populateResolutions(enhanced, c["width"].toInt(), c["height"].toInt());
      auto *dispGrid = new QGridLayout;
      dispGrid->setHorizontalSpacing(10);
      dispGrid->setVerticalSpacing(8);
      int dRow = 0;
      auto *screenCol = new QVBoxLayout;
      screenCol->setContentsMargins(0, 0, 0, 0);
      screenCol->setSpacing(6);
      screenCol->addWidget(resolution);
      screenCol->addWidget(customBox);
      dispGrid->addWidget(label("Screen size:", &d), dRow, 0, Qt::AlignRight | Qt::AlignTop);
      dispGrid->addLayout(screenCol, dRow++, 1);
      if (!osx) {
        populateDepths(enhanced, c["width"].toInt(), c["depth"].toInt());
        dispGrid->addWidget(label("Colors:", &d), dRow, 0, Qt::AlignRight);
        dispGrid->addWidget(depth, dRow++, 1);
      } else {
        depth->hide();
      }
      dispGrid->setColumnStretch(1, 1);
      displayLay->addLayout(dispGrid);

      if (quadra)
        displayLay->addWidget(checks["useEnhancedFramebuffer"]);
      else
        checks["useEnhancedFramebuffer"]->hide();

      if (ppc) {
        auto *dispNote = label(
            "Standard and ATI Radeon graphics change the Mac's resolution with the window. ATI requires the guest's ATI display software.",
            &d, "small", true);
        dispNote->ink = 0xff555555;
        displayLay->addWidget(dispNote);
      } else if (quadra) {
        auto *dispNote = label(
            "Enhanced Quadra video changes the Mac's resolution with the window. Sharp Pixels keeps complete pixels; built-in video uses a fixed resolution.",
            &d, "small", true);
        dispNote->ink = 0xff555555;
        displayLay->addWidget(dispNote);
      }
      displayLay->addStretch(1);

      connect(resolution, qOverload<int>(&QComboBox::currentIndexChanged), &d,
              [&](int) {
                const bool isCustom = resolution->currentText() == "Custom…";
                customBox->setVisible(isCustom);
                if (!isCustom) {
                  auto parts = resolution->currentText().split('x');
                  if (parts.size() == 2) {
                    customW->setText(parts[0]);
                    customH->setText(parts[1]);
                  }
                }
                if (quadra && checks.contains("useEnhancedFramebuffer"))
                  populateDepths(checks["useEnhancedFramebuffer"]->isChecked(),
                                 selectedWidth(),
                                 depth->currentData().toInt());
              });
      if (quadra) {
        connect(checks["useEnhancedFramebuffer"], &PButton::toggled, &d,
                [&](bool enh) {
                  int w = selectedWidth();
                  int h = resolution->currentText() == "Custom…"
                              ? customH->text().toInt()
                              : resolution->currentText().section('x', 1, 1).toInt();
                  populateResolutions(enh, w, h);
                  populateDepths(enh, selectedWidth(), depth->currentData().toInt());
                });
        connect(customW, &PEdit::textChanged, &d, [&](const QString &) {
          if (resolution->currentText() == "Custom…")
            populateDepths(checks["useEnhancedFramebuffer"]->isChecked(),
                           selectedWidth(), depth->currentData().toInt());
        });
      }
    }

    // --- Pane 3: Network (not Pippin, not Copland) ---
    if (!isPippin && !fixedProfile) {
      auto *netLay = addPane("network", "Network");
      netLay->addWidget(checks["networking"]);

      auto *connGroup = new PGroup("Connection Mode", &d);
      auto *connLay = new QVBoxLayout(connGroup);
      connLay->setContentsMargins(12, 22, 12, 10);
      connLay->setSpacing(6);

      auto *netModeRow = new QHBoxLayout;
      netModeRow->setSpacing(8);
      netModeRow->addWidget(label("Mode:", connGroup));
      networkModeCombo = new PCombo(connGroup);
      networkModeCombo->setObjectName("networkModeCombo");
      networkModeCombo->addItem("Shared NAT (SLIRP)", "user");
      networkModeCombo->addItem("Bridged Network", "bridged");
#ifndef Q_OS_WIN
      networkModeCombo->addItem("Virtual LAN (UDP Multicast)", "socket:mcast");
      const QString defaultSockMode = QStringLiteral("mcast");
#else
      const QString defaultSockMode = QStringLiteral("listen");
#endif
      networkModeCombo->addItem("Virtual LAN (TCP Listen)", "socket:listen");
      networkModeCombo->addItem("Virtual LAN (TCP Connect)", "socket:connect");
      const QString savedNetMode = c["networkMode"].toString("user");
      const QString savedSockMode = c["networkSocketMode"].toString(defaultSockMode);
      const QString modeKey = savedNetMode == QLatin1String("socket")
                                  ? QStringLiteral("socket:") + (savedSockMode.isEmpty() ? defaultSockMode : savedSockMode)
                                  : (savedNetMode.isEmpty() ? QStringLiteral("user") : savedNetMode);
      int nmIdx = networkModeCombo->findData(modeKey);
      networkModeCombo->setCurrentIndex(nmIdx >= 0 ? nmIdx : 0);
      netModeRow->addWidget(networkModeCombo, 1);
      connLay->addLayout(netModeRow);

      auto *netSummary = label("", connGroup, "small", true);
      netSummary->ink = 0xff555555;
      connLay->addWidget(netSummary);

      auto *netTargetWidget = new QWidget(connGroup);
      auto *netTargetRow = new QHBoxLayout(netTargetWidget);
      netTargetRow->setContentsMargins(0, 0, 0, 0);
      netTargetRow->setSpacing(6);
      auto *netTargetCaption = label("Target:", netTargetWidget);
      netTargetRow->addWidget(netTargetCaption);
      const QString initialTarget =
          savedNetMode == "socket"
              ? c["networkSocketEndpoint"].toString(
                    savedSockMode == QLatin1String("mcast") ? "230.0.0.1:1234"
                                                            : "127.0.0.1:4444")
              : c["networkInterface"].toString();
      networkTargetEdit = new PEdit(initialTarget, netTargetWidget);
      networkTargetEdit->setObjectName("networkTargetEdit");
      networkTargetEdit->setPlaceholderText(
          "Bridge/TAP name or host:port (127.0.0.1:4444)");
      netTargetRow->addWidget(networkTargetEdit, 1);
      connLay->addWidget(netTargetWidget);

      auto *pfWidget = new QWidget(connGroup);
      auto *pfLay = new QVBoxLayout(pfWidget);
      pfLay->setContentsMargins(0, 2, 0, 0);
      pfLay->setSpacing(6);
      auto *pfListContainer = new QWidget(pfWidget);
      auto *pfListLayout = new QVBoxLayout(pfListContainer);
      pfListLayout->setContentsMargins(0, 0, 0, 0);
      pfListLayout->setSpacing(4);
      pfLay->addWidget(pfListContainer);

      rebuildPortForwards = [&, pfListContainer, pfListLayout] {
        while (auto *item = pfListLayout->takeAt(0)) {
          if (auto *w = item->widget())
            w->deleteLater();
          else if (auto *l = item->layout()) {
            while (auto *sub = l->takeAt(0)) {
              if (auto *sw = sub->widget())
                sw->deleteLater();
              delete sub;
            }
          }
          delete item;  // A nested QLayout is itself the QLayoutItem.
        }
        if (portForwards.isEmpty()) {
          auto *emptyLbl = label(
              "No port forwards configured (guest sees gateway 10.0.2.2).",
              pfListContainer, "small", true);
          emptyLbl->ink = 0xff555555;
          pfListLayout->addWidget(emptyLbl);
        } else {
          for (int i = 0; i < portForwards.size(); ++i) {
            const auto &rule = portForwards[i];
            auto *row = new QHBoxLayout;
            row->setContentsMargins(0, 0, 0, 0);
            row->setSpacing(8);
            auto *ruleLbl = label(
                QString("%1 %2:%3 → guest:%4")
                    .arg(rule.normalizedProto().toUpper(), rule.effectiveHost())
                    .arg(rule.hostPort)
                    .arg(rule.guestPort),
                pfListContainer, "small");
            row->addWidget(ruleLbl);
            auto *ruleName = new PEdit(rule.label, pfListContainer);
            ruleName->setObjectName("portForwardLabel");
            ruleName->setPlaceholderText("Label");
            ruleName->setMaxLength(64);
            ruleName->setMaximumWidth(140);
            connect(ruleName, &QLineEdit::textEdited, &d, [&, i](const QString &value) {
              if (i < portForwards.size()) portForwards[i].label = value;
            });
            row->addWidget(ruleName);
            row->addStretch(1);
            auto *rmBtn = button("Remove", [&, i] {
              if (i >= 0 && i < portForwards.size()) {
                portForwards.removeAt(i);
                rebuildPortForwards();
              }
            }, pfListContainer);
            row->addWidget(rmBtn);
            pfListLayout->addLayout(row);
          }
        }
      };
      rebuildPortForwards();

      auto *pfAddRow = new QHBoxLayout;
      pfAddRow->setContentsMargins(0, 0, 0, 0);
      pfAddRow->setSpacing(6);
      auto *pfProtoCombo = new PCombo(pfWidget);
      pfProtoCombo->setObjectName("portForwardProtoCombo");
      pfProtoCombo->addItem("TCP", "tcp");
      pfProtoCombo->addItem("UDP", "udp");
      pfProtoCombo->setMaximumWidth(72);
      auto *pfHostEdit = new PEdit("127.0.0.1", pfWidget);
      pfHostEdit->setObjectName("portForwardHostEdit");
      pfHostEdit->setPlaceholderText("127.0.0.1");
      pfHostEdit->setMaximumWidth(105);
      auto *pfHostPortEdit = new PEdit("", pfWidget);
      pfHostPortEdit->setObjectName("portForwardHostPortEdit");
      pfHostPortEdit->setPlaceholderText("Host Port");
      pfHostPortEdit->setMaximumWidth(76);
      auto *pfGuestPortEdit = new PEdit("", pfWidget);
      pfGuestPortEdit->setObjectName("portForwardGuestPortEdit");
      pfGuestPortEdit->setPlaceholderText("Guest");
      pfGuestPortEdit->setMaximumWidth(66);
      auto *addPfBtn = button(
          "Add",
          [&, pfProtoCombo, pfHostEdit, pfHostPortEdit, pfGuestPortEdit] {
            bool okH = false, okG = false;
            const int hp = pfHostPortEdit->text().trimmed().toInt(&okH);
            const int gp = pfGuestPortEdit->text().trimmed().toInt(&okG);
            if (!okH || !okG)
              fail("Enter numeric Host Port and Guest Port values (1–65535).");
            PortForwardRule rule;
            rule.protocol = pfProtoCombo->currentData().toString();
            rule.hostAddress = pfHostEdit->text().trimmed();
            rule.hostPort = hp;
            rule.guestPort = gp;
            auto candidate = portForwards;
            candidate.append(rule);
            const QString err = validatePortForwards(candidate);
            if (!err.isEmpty())
              fail(err);
            portForwards = candidate;
            pfHostPortEdit->clear();
            pfGuestPortEdit->clear();
            rebuildPortForwards();
          },
          pfWidget);
      addPfBtn->setObjectName("addPortForwardButton");
      pfAddRow->addWidget(pfProtoCombo);
      pfAddRow->addWidget(pfHostEdit);
      pfAddRow->addWidget(pfHostPortEdit);
      pfAddRow->addWidget(label("→", pfWidget, "small"));
      pfAddRow->addWidget(pfGuestPortEdit);
      pfAddRow->addWidget(addPfBtn);
      pfAddRow->addStretch(1);
      pfLay->addLayout(pfAddRow);
      connLay->addWidget(pfWidget);
      checks["retroWebProxy"]->setObjectName("retroWebProxyCheck");
      connLay->addWidget(checks["retroWebProxy"]);
      auto *proxyHint = label(
          "Zero-config HTTP browsing + proxy 10.0.2.5:8080 (requires Shared NAT / SLIRP).",
          connGroup, "small", true);
      proxyHint->ink = 0xff555555;
      connLay->addWidget(proxyHint);
      netLay->addWidget(connGroup);

      auto *hwGroup = new PGroup("Ethernet Hardware", &d);
      auto *hwLay = new QVBoxLayout(hwGroup);
      hwLay->setContentsMargins(12, 22, 12, 10);
      hwLay->setSpacing(6);

      auto *nicRow = new QHBoxLayout;
      nicRow->setSpacing(8);
      nicRow->addWidget(label("Adapter:", hwGroup));
      nicModelCombo = new PCombo(hwGroup);
      nicModelCombo->setObjectName("nicModelCombo");
      nicModelCombo->addItem("Automatic", "auto");
      if (quadra) {
        nicModelCombo->addItem("Sonic DP83932", "dp83932");
      } else {
        nicModelCombo->addItem("Apple SunGEM", "sungem");
        nicModelCombo->addItem("Realtek RTL8139", "rtl8139");
        nicModelCombo->addItem("Novell NE2000 PCI", "ne2k_pci");
        nicModelCombo->addItem("AMD PCnet-PCI II", "pcnet");
        nicModelCombo->addItem("Intel PRO/1000 (e1000)", "e1000");
      }
      const QString savedNIC = c["networkNICModel"].toString("auto");
      int nicIdx = nicModelCombo->findData(savedNIC.isEmpty() ? "auto" : savedNIC);
      nicModelCombo->setCurrentIndex(nicIdx >= 0 ? nicIdx : 0);
      nicRow->addWidget(nicModelCombo, 1);
      hwLay->addLayout(nicRow);

      auto *macRow = new QHBoxLayout;
      macRow->setSpacing(6);
      macRow->addWidget(label("MAC Address:", hwGroup));
      networkMacEdit = new PEdit(c["networkMACAddress"].toString(), hwGroup);
      networkMacEdit->setObjectName("networkMacEdit");
      networkMacEdit->setPlaceholderText(quadra ? "Automatic (08:00:07:…)" : "Automatic");
      networkMacEdit->setMinimumWidth(145);
      networkMacEdit->setMaximumWidth(175);
      macRow->addWidget(networkMacEdit);
      macRow->addWidget(button("Generate", [&, quadra] {
        networkMacEdit->setText(randomUnicastMac(quadra));
        networkMacEdit->setCursorPosition(0);
      }, hwGroup));
      macRow->addWidget(button("Clear", [&] {
        networkMacEdit->clear();
      }, hwGroup));
      macRow->addStretch(1);
      hwLay->addLayout(macRow);
      if (quadra) {
        auto *macNote = label(
            "Quadra 800 enforces Apple's 08:00:07 OUI prefix on SONIC Ethernet.",
            hwGroup, "small", true);
        macNote->ink = 0xff555555;
        hwLay->addWidget(macNote);
      }
      netLay->addWidget(hwGroup);
      netLay->addStretch(1);

      auto syncNetworkUi = [&, connGroup, hwGroup, netSummary, netTargetWidget,
                            netTargetCaption, pfWidget] {
        const bool netOn = checks["networking"]->isChecked();
        connGroup->setEnabled(netOn);
        hwGroup->setEnabled(netOn);
        const QString nmRaw = networkModeCombo->currentData().toString();
        const bool isUser = nmRaw == "user" || nmRaw.isEmpty();
        const bool isBridged = nmRaw == "bridged";
        const bool isSocket = nmRaw.startsWith("socket:");
        netSummary->setText(
            isUser
                ? QStringLiteral("Shares this computer's Internet connection via QEMU NAT (10.0.2.0/24). Supports port forwarding.")
            : isBridged
#ifdef Q_OS_WIN
                ? QStringLiteral("Connects directly to a Windows TAP/bridge adapter name.")
#else
                ? QStringLiteral("Connects directly to a host Linux bridge interface (for example br0).")
#endif
            : nmRaw == "socket:mcast"
                ? QStringLiteral("Virtual LAN over UDP multicast between ClassicMac instances on the same host/LAN.")
            : nmRaw == "socket:listen"
                ? QStringLiteral("Waits for an incoming TCP Virtual LAN connection on host:port.")
                : QStringLiteral("Connects to a listening Virtual LAN peer at host:port."));
        netTargetWidget->setVisible(isBridged || isSocket);
        netTargetCaption->setText(
            isBridged
#ifdef Q_OS_WIN
                ? QStringLiteral("TAP / Bridge:")
#else
                ? QStringLiteral("Bridge:")
#endif
                : QStringLiteral("Endpoint:"));
        networkTargetEdit->setPlaceholderText(
            isBridged ? QStringLiteral("Bridge or TAP interface name")
                      : (nmRaw == "socket:mcast" ? QStringLiteral("230.0.0.1:1234")
                                                 : QStringLiteral("127.0.0.1:4444")));
        pfWidget->setVisible(isUser);
        if (checks.contains("retroWebProxy"))
          checks["retroWebProxy"]->setEnabled(netOn && isUser);
      };
      syncNetworkUi();
      connect(checks["networking"], &PButton::toggled, &d,
              [syncNetworkUi](bool) { syncNetworkUi(); });
      connect(networkModeCombo, qOverload<int>(&QComboBox::currentIndexChanged),
              &d, [syncNetworkUi](int) { syncNetworkUi(); });
    }

    // --- Pane 4: Sharing & Storage (not Pippin) ---
    if (!isPippin && !retro) {
      auto *shareLay = addPane("sharing", "Sharing & Storage");
      if (!fixedProfile) {
        auto *bootDiskGroup = new PGroup("Startup Hard Disk", &d);
        auto *bdLay = new QVBoxLayout(bootDiskGroup);
        bdLay->setContentsMargins(12, 22, 12, 10);
        bdLay->setSpacing(6);
        auto *bdRow = new QHBoxLayout;
        bdRow->setSpacing(8);
        auto *diskSizeLbl = label(
            QString("Capacity: %1 GB (%2)")
                .arg(c["diskSizeGB"].toInt())
                .arg(c["diskImageName"].toString("disk.img")),
            bootDiskGroup, "small");
        diskSizeLbl->setObjectName("startupDiskSizeLabel");
        auto *expandDiskBtn = button(
            "Expand Disk…",
            [&, diskSizeLbl] {
              if (engines.contains(machineId))
                fail("Shut down this Mac before expanding its hard disk.");
              const int curGB = c["diskSizeGB"].toInt();
              PDialog gd("Expand Startup Hard Disk", {480, 270}, &d);
              gd.setObjectName("expandDiskDialog");
              auto gv = dialogLayout(&gd);
              gv->addWidget(label(
                  QString("Current startup disk capacity: %1 GB").arg(curGB),
                  &gd));
              auto *szRow = new QHBoxLayout;
              szRow->setSpacing(8);
              szRow->addWidget(label("New size (GB):", &gd));
              auto *szEdit =
                  new PEdit(QString::number(std::min(2048, curGB + 16)), &gd);
              szEdit->setObjectName("expandDiskSizeEdit");
              szEdit->setMaximumWidth(100);
              szRow->addWidget(szEdit);
              szRow->addWidget(label(QString("(%1–2048 GB, grow-only)").arg(curGB + 1),
                                     &gd, "small"));
              szRow->addStretch();
              gv->addLayout(szRow);
              const QString osHint =
                  osx ? QStringLiteral(
                            "This operation only grows the virtual disk and cannot be "
                            "undone (create a Checkpoint first). After starting up Mac OS X, "
                            "use Disk Utility or Terminal (diskutil resizeVolume) to expand "
                            "the partition into the new free space.")
                      : QStringLiteral(
                            "This operation only grows the virtual disk and cannot be "
                            "undone (create a Checkpoint first). Classic Mac OS HFS/HFS+ "
                            "volumes cannot expand in place; initialize the added space as "
                            "an additional partition or clone onto a larger volume.");
              auto *hintLbl = label(osHint, &gd, "small", true);
              hintLbl->ink = 0xff555555;
              gv->addWidget(hintLbl);
              gv->addStretch();
              auto *cancelG = button("Cancel", [&] { gd.done(0); }, &gd, true);
              auto *growBtn = button("Expand Disk", [&] { gd.done(1); }, &gd);
              growBtn->setObjectName("confirmExpandDiskButton");
              buttonRow(gv, {cancelG, growBtn});
              if (gd.exec() != 1)
                return;
              bool okSz = false;
              const int targetGB = szEdit->text().trimmed().toInt(&okSz);
              if (!okSz || targetGB <= curGB || targetGB > 2048)
                fail(QString("Enter a new disk size between %1 and 2048 GB.")
                         .arg(curGB + 1));
              if (engines.contains(machineId))
                fail("Shut down this Mac before expanding its hard disk.");
              Model::Machine updated = Model::readMachine(m->folder);
              Model::growMachineDisk(updated, targetGB);
              c["diskSizeGB"] = updated.config["diskSizeGB"];
              for (auto &item : machines) {
                if (item.id() == machineId) {
                  item.config["diskSizeGB"] = c["diskSizeGB"];
                  break;
                }
              }
              diskSizeLbl->setText(
                  QString("Capacity: %1 GB (%2)")
                      .arg(c["diskSizeGB"].toInt())
                      .arg(c["diskImageName"].toString("disk.img")));
              if (auto *gl = d.findChild<PLabel *>("generalDiskSizeLabel")) {
                gl->setText(
                    QString("Hard disk: %1 GB").arg(c["diskSizeGB"].toInt()));
              }
              render();
            },
            bootDiskGroup);
        expandDiskBtn->setObjectName("expandDiskButton");
        expandDiskBtn->setEnabled(!engines.contains(machineId));
        bdRow->addWidget(diskSizeLbl, 1);
        bdRow->addWidget(expandDiskBtn);
        bdLay->addLayout(bdRow);
        shareLay->addWidget(bootDiskGroup);
      }
      auto *shareGroup = new PGroup("Shared Folder", &d);
      auto *sgLay = new QVBoxLayout(shareGroup);
      sgLay->setContentsMargins(12, 22, 12, 10);
      sgLay->setSpacing(6);
      if (!Model::supportsHostSharing() || osxOnly || fixedProfile) {
        const QString msg = osxOnly
            ? QStringLiteral("Shared folders are unavailable for Mac OS X on Power Mac G4.")
            : fixedProfile
                ? QStringLiteral("Shared folders are unavailable for Copland.")
                : QStringLiteral("Shared folders are unavailable on this platform.");
        sgLay->addWidget(label(msg, shareGroup, "regular", true));
      } else {
        sgLay->addWidget(label(
            "Share a folder from this computer. It appears on the classic Mac's desktop as a disk.",
            shareGroup, "small", true));
        auto *shareLabel = label("", shareGroup, "small", true);
        auto *chooseShare = button("Choose Folder…", nullptr, shareGroup);
        auto *turnOffShare = button("Stop Sharing", nullptr, shareGroup);
        auto *shareNote = label("", shareGroup, "small", true);
        shareNote->ink = 0xff555555;
        auto syncShare = [&, shareLabel, chooseShare, turnOffShare, shareNote] {
          const auto folderName = QFileInfo(sharedPath).fileName();
          shareLabel->setText(
              sharedPath.isEmpty()
                  ? QStringLiteral("No folder shared")
                  : (folderName.isEmpty() ? QDir::toNativeSeparators(sharedPath)
                                          : folderName) +
                        QStringLiteral(" — ") +
                        QDir::toNativeSeparators(sharedPath));
          shareLabel->setToolTip(QDir::toNativeSeparators(sharedPath));
          chooseShare->setText(sharedPath.isEmpty() ? "Choose Folder…"
                                                    : "Choose Another…");
          turnOffShare->setEnabled(!sharedPath.isEmpty());
          shareNote->setText(
              sharedPath.isEmpty()
                  ? QString()
                  : QStringLiteral("Appears as the disk “%1”.").arg(Model::sharedVolumeName(sharedPath, c["sharedVolumeName"].toString())) +
                        (g5 ? QStringLiteral(" Requires osx9p in Mac OS X.") : QString()));
          shareNote->setVisible(!sharedPath.isEmpty());
        };
        connect(turnOffShare, &PButton::clicked, &d, [&, syncShare] {
          sharedPath.clear();
          syncShare();
        });
        connect(chooseShare, &PButton::clicked, &d, [&, syncShare] {
          auto path = QFileDialog::getExistingDirectory(
              &d, "Share a Folder with This Mac",
              sharedPath.isEmpty() ? Model::documents() : sharedPath);
          if (!path.isEmpty()) {
            sharedPath = path;
            syncShare();
          }
        });
        syncShare();
        sgLay->addWidget(shareLabel);
        auto *shareBtnRow = new QHBoxLayout;
        shareBtnRow->setSpacing(8);
        shareBtnRow->addWidget(chooseShare);
        shareBtnRow->addWidget(turnOffShare);
        shareBtnRow->addStretch(1);
        sgLay->addLayout(shareBtnRow);
        sgLay->addWidget(shareNote);
      }
      shareLay->addWidget(shareGroup);

      auto *disksGroup = new PGroup("Additional Hard Drives", &d);
      auto *dgLay = new QVBoxLayout(disksGroup);
      dgLay->setContentsMargins(12, 22, 12, 10);
      dgLay->setSpacing(6);
      if (!Model::supportsExtraDisks(fam)) {
        dgLay->addWidget(label(
            "Additional hard drives are not supported for this Mac model.",
            disksGroup, "regular", true));
      } else {
        auto *diskDesc = label(
            QString("Attach up to %1 additional raw or QCOW2 hard drive images.")
                .arg(Model::kMaxExtraDisks),
            disksGroup, "small", true);
        diskDesc->ink = 0xff555555;
        dgLay->addWidget(diskDesc);

        auto *disksContainer = new QWidget(disksGroup);
        auto *disksLayout = new QVBoxLayout(disksContainer);
        disksLayout->setContentsMargins(0, 0, 0, 0);
        disksLayout->setSpacing(4);
        dgLay->addWidget(disksContainer);

        auto *addDiskBtn = button("Add Disk Image…", nullptr, disksGroup);
        addDiskBtn->setObjectName("addExtraDiskButton");

        rebuildExtraDisks = [&, disksContainer, disksLayout, addDiskBtn] {
          while (auto *item = disksLayout->takeAt(0)) {
            if (auto *w = item->widget())
              w->deleteLater();
            else if (auto *l = item->layout()) {
              while (auto *sub = l->takeAt(0)) {
                if (auto *sw = sub->widget())
                  sw->deleteLater();
                delete sub;
              }
            }
            delete item;  // A nested QLayout is itself the QLayoutItem.
          }
          if (extraDiskPaths.isEmpty()) {
            auto *emptyLbl = label("No additional hard drives attached.",
                                   disksContainer, "small");
            emptyLbl->ink = 0xff555555;
            disksLayout->addWidget(emptyLbl);
          } else {
            for (int i = 0; i < extraDiskPaths.size(); ++i) {
              const QString &path = extraDiskPaths[i];
              auto *row = new QHBoxLayout;
              row->setContentsMargins(0, 0, 0, 0);
              row->setSpacing(8);
              const QString fmt = path.endsWith(".qcow2", Qt::CaseInsensitive)
                                      ? QStringLiteral("QCOW2")
                                      : QStringLiteral("Raw");
              const QString fileName = QFileInfo(path).fileName();
              auto *lbl = label(
                  QString("%1 (%2)").arg(
                      fileName.isEmpty() ? QDir::toNativeSeparators(path)
                                         : fileName,
                      fmt),
                  disksContainer, "small");
              lbl->setToolTip(QDir::toNativeSeparators(path));
              row->addWidget(lbl, 1);
              auto *rmBtn = button("Remove", [&, i] {
                if (i >= 0 && i < extraDiskPaths.size()) {
                  extraDiskPaths.removeAt(i);
                  rebuildExtraDisks();
                }
              }, disksContainer);
              row->addWidget(rmBtn);
              disksLayout->addLayout(row);
            }
          }
          addDiskBtn->setEnabled(extraDiskPaths.size() < Model::kMaxExtraDisks);
        };
        connect(addDiskBtn, &PButton::clicked, &d, [&] {
          if (extraDiskPaths.size() >= Model::kMaxExtraDisks)
            fail(QString("You can attach at most %1 additional hard drives.")
                     .arg(Model::kMaxExtraDisks));
          const QString path = QFileDialog::getOpenFileName(
              &d, "Choose Additional Hard Drive Image",
              m ? m->folder : Model::documents(),
              "Disk images (*.img *.qcow2 *.raw *.dsk *.hdv);;All files (*)");
          if (path.isEmpty())
            return;
          auto canonicalOrClean = [](const QString &p) {
            const QString can = QFileInfo(p).canonicalFilePath();
            return can.isEmpty() ? QDir::cleanPath(p) : can;
          };
          const QString candidateKey = canonicalOrClean(path);
          const QString bootDisk =
              m ? canonicalOrClean(m->folder + "/" +
                                   c["diskImageName"].toString("disk.img"))
                : QString();
#ifdef Q_OS_WIN
          const Qt::CaseSensitivity pathCase = Qt::CaseInsensitive;
#else
          const Qt::CaseSensitivity pathCase = Qt::CaseSensitive;
#endif
          if (!bootDisk.isEmpty() &&
              candidateKey.compare(bootDisk, pathCase) == 0) {
            fail("The startup hard disk cannot be added as an additional drive.");
          }
          for (const QString &existing : extraDiskPaths) {
            if (canonicalOrClean(existing).compare(candidateKey, pathCase) == 0)
              fail("That disk image is already attached.");
          }
          extraDiskPaths.append(path);
          rebuildExtraDisks();
        });
        rebuildExtraDisks();
        auto *addDiskRow = new QHBoxLayout;
        addDiskRow->setContentsMargins(0, 0, 0, 0);
        addDiskRow->addWidget(addDiskBtn);
        addDiskRow->addStretch(1);
        dgLay->addLayout(addDiskRow);
      }
      shareLay->addWidget(disksGroup);

      if (!fixedProfile) {
        auto *bootGroup = new PGroup("Startup & Tools", &d);
        auto *bootLay = new QVBoxLayout(bootGroup);
        bootLay->setContentsMargins(12, 22, 12, 10);
        bootLay->setSpacing(6);
        if (!osx)
          bootLay->addWidget(checks["toolsCDInserted"]);
        else
          checks["toolsCDInserted"]->hide();
        bootLay->addWidget(checks["bootFromCD"]);
        if (quadra) {
          bootLay->addWidget(checks["bootFromFloppy"]);
          checks["bootFromFloppy"]->setEnabled(
              !c["floppyImagePath"].toString().isEmpty());
          connect(checks["bootFromCD"], &PButton::toggled, &d, [&](bool on) {
            if (on)
              checks["bootFromFloppy"]->setChecked(false);
          });
          connect(checks["bootFromFloppy"], &PButton::toggled, &d, [&](bool on) {
            if (on)
              checks["bootFromCD"]->setChecked(false);
          });
        } else {
          checks["bootFromFloppy"]->hide();
        }
        shareLay->addWidget(bootGroup);
      }
      shareLay->addStretch(1);
    }

    // --- Pane 5: Printing (not Pippin, not Copland) ---
    if (!isPippin && !fixedProfile) {
      auto *printLay = addPane("printing", "Printing");
      printLay->addWidget(checks["printingEnabled"]);

      auto *printRow = new QHBoxLayout;
      printRow->setSpacing(8);
      printRow->addWidget(label("Printer:", &d));
      printerCombo = new PCombo(&d);
      printerCombo->setObjectName("printerCombo");
      printerCombo->setAccessibleName("Printer");
      auto populatePrinters = [printerCombo](const QString &desired) {
        QSignalBlocker block(printerCombo);
        printerCombo->clear();
        const auto printers = Printer::availablePrinters();
        QString defName;
        for (const auto &p : printers) {
          if (p.isDefault) {
            defName = p.displayName.isEmpty() ? p.queueName : p.displayName;
            break;
          }
        }
        if (defName.isEmpty())
          defName = Printer::defaultPrinterName();
        printerCombo->addItem(
            defName.isEmpty()
                ? QStringLiteral("System Default")
                : QStringLiteral("System Default (%1)").arg(defName),
            QString());
        for (const auto &p : printers) {
          const QString text =
              (p.displayName.isEmpty() || p.displayName == p.queueName)
                  ? p.queueName
                  : QStringLiteral("%1 (%2)").arg(p.displayName, p.queueName);
          printerCombo->addItem(text, p.queueName);
        }
        printerCombo->addItem(QStringLiteral("Save as PDF (Printed PDFs)"),
                              QStringLiteral("pdf"));
        if (!desired.isEmpty() && printerCombo->findData(desired) < 0)
          printerCombo->addItem(desired + QStringLiteral(" (saved)"), desired);
        const int idx = printerCombo->findData(desired);
        printerCombo->setCurrentIndex(idx >= 0 ? idx : 0);
      };
      populatePrinters(c["printerName"].toString());
      printRow->addWidget(printerCombo, 1);
      printLay->addLayout(printRow);

      auto *printBtns = new QHBoxLayout;
      printBtns->setSpacing(8);
      auto *refreshPrinters = button(
          "Refresh Printers",
          [printerCombo, populatePrinters] {
            populatePrinters(printerCombo->currentData().toString());
          },
          &d);
      refreshPrinters->setObjectName("refreshPrintersButton");
      printBtns->addWidget(refreshPrinters);
      auto *testPageBtn = button(
          "Print Test Page",
          [&, printerCombo] {
            const QString target = printerCombo->currentData().toString();
            const QString labelText =
                target == QStringLiteral("pdf")
                    ? QStringLiteral("Print to PDF")
                    : target.isEmpty()
                          ? (Printer::defaultPrinterName().isEmpty()
                                 ? QStringLiteral("System Default")
                                 : Printer::defaultPrinterName())
                          : target;
            const QByteArray ps = Printer::generateTestPostScript(
                labelText, QStringLiteral(CLASSICMAC_VERSION));
            QString err, savedPath;
            if (!Printer::submitJob(ps, QStringLiteral("ClassicMac Test Page"),
                                    target, Printer::defaultPdfDir(*m), &err,
                                    &savedPath)) {
              fail(err);
            }
            PDialog okDlg("Test Page", {440, 170}, &d);
            auto ov = dialogLayout(&okDlg);
            ov->addWidget(label(
                savedPath.isEmpty()
                    ? QStringLiteral("Test page sent to printer.")
                    : QStringLiteral("Test page saved to:\n") +
                          QDir::toNativeSeparators(savedPath),
                &okDlg, "regular", true));
            ov->addStretch();
            buttonRow(ov, {button("OK", [&] { okDlg.done(); }, &okDlg, true)});
            okDlg.exec();
          },
          &d);
      testPageBtn->setObjectName("testPrintPageButton");
      printBtns->addWidget(testPageBtn);
      printBtns->addStretch(1);
      printLay->addLayout(printBtns);

      auto *slirpWarn = label(
          "Note: Virtual Printing uses SLIRP guestfwd and is inactive unless Ethernet networking is off or set to Shared NAT (SLIRP).",
          &d, "small", true);
      slirpWarn->ink = 0xff990000;
      auto syncSlirpWarn = [&, slirpWarn] {
        const bool netOn = checks["networking"]->isChecked();
        const QString nmRaw = networkModeCombo ? networkModeCombo->currentData().toString() : QStringLiteral("user");
        slirpWarn->setVisible(netOn && nmRaw != "user" && !nmRaw.isEmpty());
      };
      syncSlirpWarn();
      if (networkModeCombo) {
        connect(checks["networking"], &PButton::toggled, &d,
                [syncSlirpWarn](bool) { syncSlirpWarn(); });
        connect(networkModeCombo, qOverload<int>(&QComboBox::currentIndexChanged),
                &d, [syncSlirpWarn](int) { syncSlirpWarn(); });
      }
      printLay->addWidget(slirpWarn);

#ifdef Q_OS_WIN
      const QString guestAddr = QStringLiteral("10.0.2.2");
#else
      const QString guestAddr = QStringLiteral("10.0.2.4");
#endif
      auto *printNote = label(
          QStringLiteral("Guest printer address: %1 · LPD queue: classicmac · "
                         "IPP: 631 · JetDirect: 9100")
              .arg(guestAddr),
          &d, "small", true);
      printNote->ink = 0xff555555;
      printLay->addWidget(printNote);
      printLay->addStretch(1);
    }

    // --- Pane 6: Controls (Pippin only) ---
    if (isPippin) {
      auto *ctrlLay = addPane("controls", "Controls");
      auto *ew = new Pippin::ControlsWidget(editedPippinControls, &d);
      ctrlLay->addWidget(ew, 1);
      connect(ew, &Pippin::ControlsWidget::controlsChanged, &d,
              [&](const Pippin::Controls &next) { editedPippinControls = next; });
    }
  }
  buttonRow(v, {button("Cancel", [&] { d.done(0); }, &d),
                button(
                    create ? "Create" : "Save",
                    [&] {
                      const auto cleanName = Model::sanitizedName(name->text());
                      if (cleanName.isEmpty())
                        fail("Enter a name for this Mac.");
                      if (create) {
                        const auto newFamily = family->currentData().toString();
                        const auto diskSize = capacity->currentData().toInt();
                        auto machine = background<Model::Machine>(
                            &d, "Creating Mac",
                            [=](std::atomic_bool &cancel, Library::Progress prog) {
                              QString effectiveCd = cdPath;
                              if (newFamily == "pippin" && !cdPath.isEmpty()) {
                                const QString ext = QFileInfo(cdPath).suffix().toLower();
                                if (ext == "bin" || ext == "cue") {
                                  const QString dst = Pippin::mediaDirectory() + "/" +
                                                      QFileInfo(cdPath).completeBaseName() +
                                                      " (Pippin).iso";
                                  effectiveCd = Pippin::convertLocalDisc(cdPath, dst, cancel, prog);
                                }
                              }
                              return Model::createMachine(cleanName, newFamily,
                                                          diskSize,
                                                          Model::documents(),
                                                          effectiveCd);
                            },
                            false);
                        registerMachine(machine);
                      } else {
                        auto next = c;
                        next["name"] = cleanName;
                        if (!fixedProfile) {
                          bool ok = false;
                          int n = ram->text().toInt(&ok);
                          if (!ok || n < minRam || n > maxRam)
                            fail(QString("Enter memory between %1 and %2 MB.")
                                     .arg(minRam)
                                     .arg(maxRam));
                          next["ramMB"] = n;
                        }
                        if (isPippin) {
                          const QString vo = pippinVideoCombo->currentData().toString();
                          next["pippinVideoOut"] = vo;
                          next["width"] = 640;
                          next["height"] = vo == "pal" ? 512 : 480;
                          if (pippinRomPath.isEmpty())
                            next.remove("pippinROMPath");
                          else
                            next["pippinROMPath"] = pippinRomPath;
                          next["pippinControls"] = editedPippinControls.toJson();
                        } else if (!fixedProfile) {
                          int nextW = 0, nextH = 0;
                          if (resolution->currentText() == "Custom…") {
                            bool okW = false, okH = false;
                            nextW = customW->text().toInt(&okW);
                            nextH = customH->text().toInt(&okH);
                            if (!okW || !okH || nextW < 480 || nextW > 3840 ||
                                nextH < 480 || nextH > 2160)
                              fail("Enter a custom resolution between 480×480 and 3840×2160.");
                          } else {
                            auto r = resolution->currentText().split('x');
                            nextW = r.value(0).toInt();
                            nextH = r.value(1).toInt();
                          }
                          next["width"] = nextW;
                          next["height"] = nextH;
                          if (!osx)
                            next["depth"] = depth->currentData().toInt();
                          if (ppc || g5)
                            next["graphicsCard"] =
                                graphics->currentData().toString();
                          if (g5) {
                            next["cpuCount"] = cpuCombo->currentData().toInt();
                            if (g5RomPath.isEmpty())
                              next.remove("g5GraphicsROMPath");
                            else
                              next["g5GraphicsROMPath"] = g5RomPath;
                            if (next["graphicsCard"] == "atiRadeon9800")
                              next["g5GraphicsGLMode"] =
                                  glMode->currentData().toString();
                            else
                              next.remove("g5GraphicsGLMode");
                          }
                        }
                        for (auto it = checks.begin(); it != checks.end(); ++it)
                          next[it.key()] = it.value()->isChecked();
                        if (printerCombo && !fixedProfile && !isPippin) {
                          const QString chosenPrinter =
                              printerCombo->currentData().toString().trimmed();
                          if (chosenPrinter.isEmpty())
                            next.remove("printerName");
                          else
                            next["printerName"] = chosenPrinter;
                        }
                        if (networkModeCombo && !fixedProfile && !isPippin) {
                          const QString nmRaw = networkModeCombo->currentData().toString();
                          QString nm = nmRaw;
                          if (nmRaw.startsWith("socket:")) {
                            nm = QStringLiteral("socket");
                            next["networkMode"] = nm;
                            next["networkSocketMode"] = nmRaw.section(':', 1, 1);
                          } else {
                            next.remove("networkSocketMode");
                            if (nm.isEmpty() || nm == "user")
                              next.remove("networkMode");
                            else
                              next["networkMode"] = nm;
                          }
                          const QString nic = nicModelCombo ? nicModelCombo->currentData().toString() : QString();
                          if (nic.isEmpty() || nic == "auto")
                            next.remove("networkNICModel");
                          else
                            next["networkNICModel"] = nic;
                          const QString mac = networkMacEdit ? networkMacEdit->text().trimmed() : QString();
                          if (mac.isEmpty())
                            next.remove("networkMACAddress");
                          else
                            next["networkMACAddress"] = mac;
                          const QString tgt = networkTargetEdit ? networkTargetEdit->text().trimmed() : QString();
                          if (nm == "socket") {
                            if (tgt.isEmpty())
                              next.remove("networkSocketEndpoint");
                            else
                              next["networkSocketEndpoint"] = tgt;
                          } else if (nm == "bridged") {
                            if (tgt.isEmpty())
                              next.remove("networkInterface");
                            else
                              next["networkInterface"] = tgt;
                          }
                          if (nm.isEmpty() || nm == "user") {
                            if (portForwards.isEmpty()) {
                              next.remove("networkPortForwards");
                            } else {
                              const QString pfErr = validatePortForwards(portForwards);
                              if (!pfErr.isEmpty())
                                fail(pfErr);
                              QJsonArray pfArr;
                              for (const auto &rule : portForwards) {
                                QJsonObject obj;
                                obj["protocol"] = rule.normalizedProto();
                                const QString ha = rule.hostAddress.trimmed();
                                if (!ha.isEmpty())
                                  obj["hostAddress"] = ha;
                                obj["hostPort"] = rule.hostPort;
                                obj["guestPort"] = rule.guestPort;
                                if (!rule.label.trimmed().isEmpty())
                                  obj["label"] = rule.label.trimmed();
                                pfArr.append(obj);
                              }
                              next["networkPortForwards"] = pfArr;
                            }
                          } else {
                            next.remove("networkPortForwards");
                          }
                        }
                        if (mouseDpiEdit) {
                          const QString dpiText = mouseDpiEdit->text().trimmed();
                          if (dpiText.isEmpty() ||
                              dpiText.compare("Auto", Qt::CaseInsensitive) == 0) {
                            next.remove("mouseDPI");
                          } else {
                            bool okDpi = false;
                            const int dpiVal = dpiText.toInt(&okDpi);
                            if (!okDpi || dpiVal < 100 || dpiVal > 100000)
                              fail("Enter a mouse DPI between 100 and 100000, "
                                   "or leave blank for Auto.");
                            next["mouseDPI"] = dpiVal;
                          }
                        }
                        if (Model::supportsHostSharing() && !osxOnly && !fixedProfile && !isPippin) {
                          if (sharedPath.isEmpty())
                            next.remove("sharedFolderPath");
                          else {
                            next["sharedFolderPath"] = sharedPath;
                            if (next["sharedVolumeName"] == "Shared Files") next.remove("sharedVolumeName");
                          }
                        }
                        if (Model::supportsExtraDisks(fam)) {
                          if (extraDiskPaths.isEmpty()) {
                            next.remove("extraDiskPaths");
                          } else {
                            QJsonArray extraArr;
                            for (const auto &p : extraDiskPaths)
                              extraArr.append(p);
                            next["extraDiskPaths"] = extraArr;
                          }
                        } else {
                          next.remove("extraDiskPaths");
                        }
                        settingsSaved(next);
                      }
                      d.done();
                    },
                    &d, true)});
  d.exec();
}
void App::showMedia(QWidget *parent) {
  static QMap<QString, QPointer<PDialog>> mediaDialogs;
  auto m = current();
  if (!m)
    return;
  const QString machineId = m->id();
  if (auto existing = mediaDialogs.value(machineId)) {
    existing->show();
    existing->raise();
    existing->activateWindow();
    return;
  }
  const QString family = m->family();
  const bool osx = Model::isOSXFamily(family);
  const bool osxOnly = family == "powerMacOSX";
  const bool copland = family == "powerMac7500";
  const bool quadra = family == "quadra800";
  PDialog d("Media", {540, 460}, parent ? parent : this);
  mediaDialogs[machineId] = &d;
  auto v = dialogLayout(&d);
  v->addWidget(label(m->name(), &d));
  v->addWidget(label(
      quadra
          ? "Choose CD, floppy, or startup media for this Mac. CDs, Tools, and floppies apply live while running; startup and sharing changes apply next startup."
          : "Choose CD or startup media for this Mac. CD changes apply live while running (eject mounted discs on the Mac desktop first for a clean unmount).",
      &d, "regular", true));
  auto findMachine = [&]() -> Model::Machine * {
    for (auto &item : machines)
      if (item.id() == machineId)
        return &item;
    return nullptr;
  };
  auto selectMachine = [&]() -> Model::Machine * {
    auto *cur = findMachine();
    if (!cur)
      fail("This Mac is no longer in your library.");
    for (int i = 0; i < machines.size(); ++i)
      if (machines[i].id() == machineId) {
        if (selected != i)
          select(i);
        break;
      }
    return findMachine();
  };
  auto ensureStoppedForSharedOrBoot = [&]() -> Model::Machine * {
    if (engines.contains(machineId))
      fail("Shut down this Mac before changing shared folders or startup options.");
    return selectMachine();
  };
  auto confirmForceDisc = [&](const QString &acceptLabel,
                              const QString &message) -> bool {
    PDialog cd("Disc in Use", {460, 175}, &d);
    auto cv = dialogLayout(&cd);
    cv->addWidget(label(message, &cd, "regular", true), 1);
    auto cancel = button("Cancel", [&] { cd.done(0); }, &cd, true);
    auto forceBtn = button(acceptLabel, [&] { cd.done(1); }, &cd);
    buttonRow(cv, {cancel, forceBtn});
    return cd.exec() == 1;
  };
  QMap<QString, MediaDriveStatus> liveStatus;
  auto refreshSnapshot = [&] {
    liveStatus.clear();
    if (auto *e = engines.value(machineId); e && e->running) {
      try {
        liveStatus = e->queryMedia();
      } catch (...) {
      }
    }
  };
  auto deviceForKey = [&](const QString &key) -> QString {
    if (key == "cdImagePath")
      return QStringLiteral("cd0");
    if (key == "floppyImagePath")
      return QStringLiteral("fd0");
    return {};
  };
  auto driveIsLive = [&](const QString &device) -> bool {
    auto *e = engines.value(machineId);
    if (!e || !e->running || device.isEmpty())
      return false;
    return liveStatus.contains(device) && liveStatus[device].removable;
  };
  QList<std::function<void()>> updates;
  auto refreshMedia = [&] {
    refreshSnapshot();
    for (auto &update : updates)
      update();
  };
  if (auto *e = engines.value(machineId)) {
    connect(e, &Engine::mediaChanged, &d, [refreshMedia] { refreshMedia(); });
  }
  auto applyLiveInsert = [&](Engine *e, const QString &dev, const QString &path) {
    bool needsForce = false;
    e->insertMedia(dev, path, false, &needsForce);
    if (needsForce) {
      if (!confirmForceDisc(
              "Force Replace",
              "Mac OS is currently using the inserted disc. Eject it from the Mac desktop first so the replacement mounts cleanly, or Force Replace now.")) {
        return false;
      }
      e->insertMedia(dev, path, true, nullptr);
    }
    return true;
  };
  auto applyLiveEject = [&](Engine *e, const QString &dev) {
    bool needsForce = false;
    e->ejectMedia(dev, false, &needsForce);
    if (needsForce) {
      if (!confirmForceDisc(
              "Force Eject",
              "Mac OS is currently using this disc. Eject it from the Mac desktop first for a clean unmount, or Force Eject now.")) {
        return false;
      }
      e->ejectMedia(dev, true, nullptr);
    }
    return true;
  };
  auto attachPath = [&](const QString &key, const QString &finalPath) {
    auto *cur = selectMachine();
    const QString dev = deviceForKey(key);
    if (auto *e = engines.value(machineId); e && e->running) {
      refreshSnapshot();
      if (driveIsLive(dev)) {
        if (!applyLiveInsert(e, dev, finalPath))
          return;
      }
    }
    auto c = cur->config;
    c[key] = finalPath;
    if (key == "cdImagePath" && family == "pippin") {
      c["bootFromCD"] = true;
      c["bootFromFloppy"] = false;
    } else if (key == "cdImagePath" && !engines.contains(machineId)) {
      c["bootFromCD"] = true;
      c["bootFromFloppy"] = false;
    }
    settingsSaved(c);
    refreshMedia();
  };
  auto choose = [&](QString key, QString title, QString filters) {
    auto *cur = selectMachine();
    auto path = QFileDialog::getOpenFileName(&d, title, cur->folder, filters);
    if (!path.isEmpty()) {
      QString finalPath = path;
      if (key == "cdImagePath" && family == "pippin") {
        const QString ext = QFileInfo(path).suffix().toLower();
        if (ext == "bin" || ext == "cue") {
          const QString dst = Pippin::mediaDirectory() + "/" +
                              QFileInfo(path).completeBaseName() +
                              " (Pippin).iso";
          finalPath = background<QString>(
              &d, "Converting Pippin Disc",
              [=](std::atomic_bool &cancel, Library::Progress prog) {
                return Pippin::convertLocalDisc(path, dst, cancel, prog);
              },
              true);
        }
      }
      attachPath(key, finalPath);
    }
  };
  QList<Model::OpticalDrive> cachedOpticalDrives =
      Model::detectHostOpticalDrives();
  QString lastOpticalLookupPath;
  for (auto key :
       QStringList{"cdImagePath", "floppyImagePath", "sharedFolderPath"}) {
    if (key == "floppyImagePath" && family != "quadra800")
      continue;
    if (key == "sharedFolderPath" &&
        (!Model::supportsHostSharing() || osxOnly || copland || family == "pippin"))
      continue;
    QString title = key == "cdImagePath"       ? "CD image"
                    : key == "floppyImagePath" ? "Floppy image"
                                               : "Shared folder";
    auto mediaPath = label("", &d, "small", true);
    v->addWidget(mediaPath);
    auto *btnHost = new QWidget(&d);
    auto *row = new PFlowLayout(btnHost);
    row->setContentsMargins(0, 0, 0, 0);
    row->setSpacing(6);
    auto chooseButton = button(
        "Choose " + title + "…",
        [&, key, title] {
          if (key == "sharedFolderPath") {
            auto *cur = ensureStoppedForSharedOrBoot();
            auto path = QFileDialog::getExistingDirectory(
                &d, "Share a Folder with This Mac",
                cur->config[key].toString().isEmpty()
                    ? Model::documents()
                    : cur->config[key].toString());
            if (!path.isEmpty()) {
              cur = ensureStoppedForSharedOrBoot();
              auto c = cur->config;
              c[key] = path;
              c.remove("sharedVolumeName");
              settingsSaved(c);
              refreshMedia();
            }
          } else {
            choose(key, "Choose " + title,
                   key == "cdImagePath"
                       ? (family == "pippin"
                              ? "Pippin discs (*.iso *.bin *.cue *.img *.toast *.cdr)"
                              : "CD images (*.iso *.img *.toast *.cdr)")
                       : "Floppy images (*.img *.dsk *.ima *.raw)");
          }
        },
        btnHost);
    row->addWidget(chooseButton);
    PButton *opticalButton = nullptr;
    if (key == "cdImagePath" && !copland) {
      opticalButton = button(
          "Use Physical CD/DVD Drive…",
          [&] {
            cachedOpticalDrives = Model::detectHostOpticalDrives();
            if (cachedOpticalDrives.isEmpty())
              fail("No physical CD or DVD drives were detected on this computer.");
            QMenu driveMenu(&d);
            driveMenu.setWindowFlag(Qt::NoDropShadowWindowHint);
            for (const auto &drv : cachedOpticalDrives) {
              QString drvLabel =
                  drv.label.isEmpty() ? drv.devicePath : drv.label;
              if (!drv.volumeName.isEmpty() &&
                  !drvLabel.contains(drv.volumeName, Qt::CaseInsensitive)) {
                drvLabel += QStringLiteral(" — ") + drv.volumeName;
              }
              auto *act = driveMenu.addAction(drvLabel);
              connect(act, &QAction::triggered, &d,
                      [&, devPath = drv.devicePath] {
                        attachPath(QStringLiteral("cdImagePath"), devPath);
                      });
            }
            driveMenu.exec(QCursor::pos());
          },
          btnHost);
      opticalButton->setObjectName("usePhysicalDriveButton");
      row->addWidget(opticalButton);
    }
    auto eject = button(
        key == "sharedFolderPath" ? "Turn Off" : "Eject",
        [&, key] {
          if (key == "sharedFolderPath") {
            auto *cur = ensureStoppedForSharedOrBoot();
            auto c = cur->config;
            c.remove(key);
            settingsSaved(c);
            refreshMedia();
            return;
          }
          auto *cur = selectMachine();
          const QString dev = deviceForKey(key);
          if (auto *e = engines.value(machineId); e && e->running) {
            refreshSnapshot();
            if (driveIsLive(dev)) {
              if (!applyLiveEject(e, dev))
                return;
            }
          }
          auto c = cur->config;
          c.remove(key);
          if (key == "cdImagePath")
            c["bootFromCD"] = false;
          else if (key == "floppyImagePath")
            c["bootFromFloppy"] = false;
          settingsSaved(c);
          refreshMedia();
        },
        btnHost);
    row->addWidget(eject);
    v->addWidget(btnHost);
    updates.append([&, key, title, mediaPath, chooseButton, opticalButton, eject] {
      auto *cur = findMachine();
      auto *e = engines.value(machineId);
      const bool running = e != nullptr && e->running;
      const bool paused = running && e->paused;
      const QString dev = deviceForKey(key);
      const bool live = running && liveStatus.contains(dev) && liveStatus[dev].removable;
      const QString path = live
          ? (liveStatus[dev].inserted ? liveStatus[dev].path : QString())
          : (cur ? cur->config[key].toString() : QString());
      QString stateNote;
      if (live && liveStatus[dev].inserted) {
        if (liveStatus[dev].trayOpen)
          stateNote = QStringLiteral(" (Ejected in Mac OS)");
        else if (liveStatus[dev].locked)
          stateNote = QStringLiteral(" (Mounted)");
      }
      QString displayValue = QStringLiteral("Not inserted");
      if (!path.isEmpty()) {
        if (key == "cdImagePath" && Model::isHostOpticalPath(path)) {
          if (lastOpticalLookupPath != path) {
            lastOpticalLookupPath = path;
            bool found = false;
            for (const auto &drv : cachedOpticalDrives) {
              if (drv.devicePath == path) {
                found = true;
                break;
              }
            }
            if (!found)
              cachedOpticalDrives = Model::detectHostOpticalDrives();
          }
          QString friendly;
          for (const auto &drv : cachedOpticalDrives) {
            if (drv.devicePath == path) {
              friendly = drv.label.isEmpty() ? drv.devicePath : drv.label;
              if (!drv.volumeName.isEmpty() &&
                  !friendly.contains(drv.volumeName, Qt::CaseInsensitive)) {
                friendly += QStringLiteral(" — ") + drv.volumeName;
              }
              break;
            }
          }
          if (friendly.isEmpty())
            friendly = QStringLiteral("Physical Drive (%1)")
                           .arg(QDir::toNativeSeparators(path));
          displayValue = friendly + stateNote;
        } else {
          displayValue =
              (QFileInfo(path).fileName().isEmpty()
                   ? QDir::toNativeSeparators(path)
                   : QFileInfo(path).fileName()) +
              stateNote;
        }
      }
      mediaPath->setText(title + ": " + displayValue);
      mediaPath->setToolTip(QDir::toNativeSeparators(path));
      if (key == "sharedFolderPath") {
        chooseButton->setEnabled(!running && cur);
        eject->setEnabled(!running && cur && !path.isEmpty());
      } else {
        chooseButton->setEnabled(
            cur && !paused &&
            !(live && key == "floppyImagePath" && liveStatus[dev].inserted));
        if (opticalButton)
          opticalButton->setEnabled(cur && !paused);
        eject->setEnabled(cur && !paused && !path.isEmpty());
      }
    });
  }
  bool syncing = false;
  auto toolsCheck = new PButton("ClassicMac Tools CD", &d);
  toolsCheck->toggleButton = true;
  toolsCheck->setCheckable(true);
  if (osx || family == "pippin")
    toolsCheck->hide();
  else
    v->addWidget(toolsCheck);
  auto bootCheck = new PButton("Start from inserted CD", &d);
  bootCheck->toggleButton = true;
  bootCheck->setCheckable(true);
  if (family == "pippin")
    bootCheck->hide();
  else
    v->addWidget(bootCheck);
  auto floppyBootCheck = new PButton("Start from inserted floppy", &d);
  floppyBootCheck->toggleButton = true;
  floppyBootCheck->setCheckable(true);
  if (quadra)
    v->addWidget(floppyBootCheck);
  else
    floppyBootCheck->hide();

  const bool usbTransferSupported =
      family == "powerMacOSX" || family == "powerMacG5" ||
      (family == "powerMacG4" && !m->config["useVirtioDisk"].toBool());
  if (usbTransferSupported) {
    auto *usbGroup = new PGroup("USB Transfer Disk (Hot-Plug)", &d);
    auto *usbLay = new QVBoxLayout(usbGroup);
    usbLay->setContentsMargins(12, 22, 12, 10);
    usbLay->setSpacing(6);
    auto *usbStatus = label("", usbGroup, "small", true);
    usbStatus->setObjectName("usbTransferStatusLabel");
    usbLay->addWidget(usbStatus);
    auto *usbBtnHost = new QWidget(usbGroup);
    auto *usbRow = new PFlowLayout(usbBtnHost);
    usbRow->setContentsMargins(0, 0, 0, 0);
    usbRow->setSpacing(6);
    auto *attachUsbBtn = button(
        "Attach USB Disk…",
        [&] {
          auto *e = engines.value(machineId);
          if (!e || !e->running)
            fail("Start this Mac before hot-plugging a USB transfer disk.");
          const QString path = QFileDialog::getOpenFileName(
              &d, "Choose Writable USB Transfer Disk Image",
              m ? m->folder : Model::documents(),
              "Disk images (*.img *.raw *.qcow2 *.dmg);;All files (*)");
          if (!path.isEmpty()) {
            e->attachUsbTransferDisk(path);
            refreshMedia();
          }
        },
        usbBtnHost);
    attachUsbBtn->setObjectName("attachUsbDiskButton");
    auto *createUsbBtn = button(
        "Create Blank USB Disk…",
        [&] {
          auto *e = engines.value(machineId);
          if (!e || !e->running)
            fail("Start this Mac before creating and attaching a USB transfer disk.");
          const QString defPath =
              (m ? m->folder : Model::documents()) + "/USB Transfer Disk.img";
          const QString path = QFileDialog::getSaveFileName(
              &d, "Create 256 MB Blank USB Transfer Disk", defPath,
              "Raw disk image (*.img)");
          if (path.isEmpty())
            return;
          QFile f(path);
          if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate) ||
              !Model::makeSparse(f) || !f.resize(256LL * 1048576LL))
            fail("Could not create the blank USB transfer disk image.");
          f.close();
          e->attachUsbTransferDisk(path);
          refreshMedia();
        },
        usbBtnHost);
    createUsbBtn->setObjectName("createUsbDiskButton");
    auto *detachUsbBtn = button(
        "Detach USB Disk",
        [&] {
          auto *e = engines.value(machineId);
          if (!e || !e->running)
            return;
          e->detachUsbTransferDisk();
          refreshMedia();
        },
        usbBtnHost);
    detachUsbBtn->setObjectName("detachUsbDiskButton");
    usbRow->addWidget(attachUsbBtn);
    usbRow->addWidget(createUsbBtn);
    usbRow->addWidget(detachUsbBtn);
    usbLay->addWidget(usbBtnHost);
    auto *usbNote = label(
        "Writable live USB storage (eject from the Mac desktop before detaching).",
        usbGroup, "small", true);
    usbNote->ink = 0xff555555;
    usbLay->addWidget(usbNote);
    v->addWidget(usbGroup);
    updates.append([&, usbStatus, attachUsbBtn, createUsbBtn, detachUsbBtn] {
      auto *e = engines.value(machineId);
      const bool running = e != nullptr && e->running;
      const bool paused = running && e->paused;
      const bool attached = running && !e->usbTransferDiskPath.isEmpty();
      if (!running) {
        usbStatus->setText("Start this Mac to hot-plug a writable USB transfer disk.");
        usbStatus->setToolTip({});
      } else if (attached) {
        usbStatus->setText("Attached: " + QFileInfo(e->usbTransferDiskPath).fileName());
        usbStatus->setToolTip(QDir::toNativeSeparators(e->usbTransferDiskPath));
      } else {
        usbStatus->setText("Not attached");
        usbStatus->setToolTip({});
      }
      attachUsbBtn->setEnabled(running && !paused && !attached);
      createUsbBtn->setEnabled(running && !paused && !attached);
      detachUsbBtn->setEnabled(running && !paused && attached);
    });
  }
  auto toggleOption = [&](const QString &key, bool on) {
    if (syncing)
      return;
    auto *cur = selectMachine();
    if (key == "toolsCDInserted") {
      if (auto *e = engines.value(machineId); e && e->running) {
        refreshSnapshot();
        if (driveIsLive(QStringLiteral("tools0"))) {
          if (on) {
            if (!applyLiveInsert(
                    e, QStringLiteral("tools0"),
                    QDir::cleanPath(Model::runtime() + "/ClassicMacTools.iso"))) {
              refreshMedia();
              return;
            }
          } else {
            if (!applyLiveEject(e, QStringLiteral("tools0"))) {
              refreshMedia();
              return;
            }
          }
        }
      }
    } else if (engines.contains(machineId)) {
      refreshMedia();
      fail("Shut down this Mac before changing startup options.");
    }
    auto c = cur->config;
    c[key] = on;
    if (on && key == "bootFromCD")
      c["bootFromFloppy"] = false;
    else if (on && key == "bootFromFloppy")
      c["bootFromCD"] = false;
    settingsSaved(c);
    refreshMedia();
  };
  connect(toolsCheck, &PButton::toggled, &d,
          [&](bool on) { toggleOption("toolsCDInserted", on); });
  connect(bootCheck, &PButton::toggled, &d,
          [&](bool on) { toggleOption("bootFromCD", on); });
  connect(floppyBootCheck, &PButton::toggled, &d,
          [&](bool on) { toggleOption("bootFromFloppy", on); });
  updates.append([&] {
    syncing = true;
    auto *cur = findMachine();
    auto *e = engines.value(machineId);
    const bool running = e != nullptr && e->running;
    const bool paused = running && e->paused;
    const bool liveTools =
        running && liveStatus.contains("tools0") && liveStatus["tools0"].removable;
    toolsCheck->setChecked(
        liveTools ? liveStatus["tools0"].inserted
                  : (cur && cur->config["toolsCDInserted"].toBool()));
    toolsCheck->setEnabled(cur && (!running || (!paused && (liveTools || family == "powerMacG4"))));
    bootCheck->setChecked(cur && cur->config["bootFromCD"].toBool());
    bootCheck->setEnabled(!running && cur);
    floppyBootCheck->setChecked(cur && cur->config["bootFromFloppy"].toBool());
    floppyBootCheck->setEnabled(
        !running && cur && !cur->config["floppyImagePath"].toString().isEmpty());
    syncing = false;
  });
  refreshMedia();
  v->addStretch();
  auto power = button("Power…", [&] {
    d.done();
    if (auto engine = engines.value(machineId))
      showPowerActions(engine);
  }, &d);
  power->setVisible(engines.contains(machineId));
  QTimer mediaTimer;
  connect(&mediaTimer, &QTimer::timeout, &d, [&] {
    refreshMedia();
    power->setVisible(engines.contains(machineId));
  });
  mediaTimer.start(250);
  buttonRow(v, {power, button("Done", [&] { d.done(); }, &d, true)});
  d.exec();
}
void App::showPaste(Engine *e, QWidget *parent) {
  static QMap<QString, QPointer<PDialog>> pasteDialogs;
  QPointer<Engine> target(e);
  if (!target)
    return;
  const QString machineId = target->machine.id();
  if (auto existing = pasteDialogs.value(machineId)) {
    existing->show();
    existing->raise();
    existing->activateWindow();
    return;
  }
  PDialog d("Paste Text into Mac", {590, 400}, parent ? parent : this);
  pasteDialogs[machineId] = &d;
  auto v = dialogLayout(&d);
  v->addWidget(label("Focus the destination in Mac OS first. The Mac must use "
                     "its US keyboard layout.",
                     &d, "regular", true));
  auto edit = new QPlainTextEdit(&d);
  edit->setFrameShape(QFrame::Box);
  edit->setLineWidth(2);
  QFont bitmapFont("RetroBoot Regular");
  bitmapFont.setPixelSize(12);
  bitmapFont.setStyleStrategy(QFont::NoAntialias);
  edit->setFont(bitmapFont);
  edit->setPlainText(QApplication::clipboard()->text().left(8192));
  v->addWidget(edit, 1);
  auto slow = new PButton("Slow typing", &d);
  slow->toggleButton = true;
  slow->setCheckable(true);
  v->addWidget(slow);
  auto status = label("", &d, "small");
  v->addWidget(status);
  std::atomic_bool cancel = false;
  bool busy = false;
  d.canClose = [&] {
    if (busy) {
      cancel = true;
      status->setText("Cancelling…");
      return false;
    }
    return true;
  };
  PButton *send = nullptr;
  auto syncControls = [&] {
    const bool running = target && target->running;
    const bool paused = running && target->paused;
    const bool editable = running && !paused && !busy;
    if (send)
      send->setEnabled(editable);
    edit->setEnabled(editable);
    slow->setEnabled(editable);
    if (!running)
      status->setText("This Mac has shut down.");
    else if (paused)
      status->setText("Resume this Mac before pasting text.");
    else if (!busy && status->value == "Resume this Mac before pasting text.")
      status->setText("");
  };
  send = button(
      "Paste Text",
      [&] {
        if (!target || !target->running)
          fail("This Mac has shut down. Start it again before pasting text.");
        if (target->paused)
          fail("Resume this Mac before pasting text.");
        busy = true;
        cancel = false;
        syncControls();
        auto guard = qScopeGuard([&] {
          busy = false;
          syncControls();
        });
        const QString textPayload = edit->toPlainText();
        target->paste(textPayload, slow->isChecked(), cancel,
                      [&](int n, int total) {
                        status->setText(
                            QString("Typed %1 of %2 characters.")
                                .arg(n)
                                .arg(total));
                      });
        status->setText(cancel ? "Cancelled." : "Finished.");
      },
      &d, true);
  syncControls();
  connect(target, &Engine::changed, &d, syncControls);
  connect(target, &Engine::exited, &d, [&] {
    cancel = true;
    syncControls();
  });
  buttonRow(v, {button(
                    "Cancel",
                    [&] {
                      cancel = true;
                      if (!busy)
                        d.done();
                      else
                        status->setText("Cancelling…");
                    },
                    &d),
                send});
  d.exec();
}
void App::showSetup() {
  if (settingUp)
    return;
  settingUp = true;
  auto guard = qScopeGuard([this] { settingUp = false; });
  PDialog d("Welcome to ClassicMac", {660, 560}, this);
  auto v = dialogLayout(&d);
  auto headerRow = new QHBoxLayout;
  headerRow->setSpacing(12);
  auto appIcon = new QLabel(&d);
  appIcon->setFixedSize(40, 40);
  appIcon->setPixmap(QPixmap::fromImage(
      QImage(":/app.png").scaled(40, 40, Qt::KeepAspectRatio,
                                 Qt::SmoothTransformation)));
  headerRow->addWidget(appIcon);
  auto heading = label("Your first classic Mac", &d);
  headerRow->addWidget(heading, 1);
  v->addLayout(headerRow);
  auto stack = new QStackedWidget(&d);
  v->addWidget(stack, 1);
  QList<QWidget *> pages;
  for (int i = 0; i < 4; ++i) {
    auto p = new QWidget;
    stack->addWidget(p);
    pages << p;
  }
  auto welcome = new QVBoxLayout(pages[0]);
  welcome->setSpacing(16);
  welcome->addWidget(label("Set up a Mac", pages[0]));
  welcome->addWidget(
      label("Download a prepared Mac from the Library, bring your own "
            "installation CD, or open a .classic machine you already have.",
            pages[0], "regular", true));
  auto licenseGroup = new PGroup("Software License", pages[0]);
  auto licenseBox = new QVBoxLayout(licenseGroup);
  licenseBox->setContentsMargins(12, 24, 12, 12);
  auto license = new PButton(
      "I have the right to use the Mac OS software I choose.", licenseGroup);
  license->toggleButton = true;
  license->setCheckable(true);
  licenseBox->addWidget(license);
  welcome->addWidget(licenseGroup);
  auto openRow = new QHBoxLayout;
  openRow->addWidget(button(
      "Open an existing Mac…",
      [&] {
        importMachine();
        if (current())
          d.done();
      },
      pages[0]));
  openRow->addStretch();
  welcome->addLayout(openRow);
  welcome->addStretch();
  auto sourceLayout = new QVBoxLayout(pages[1]);
  sourceLayout->addWidget(label("How would you like to start?", pages[1]));
  auto download = new PButton("Download a pre-installed Mac", pages[1]);
  download->toggleButton = download->radio = true;
  download->setCheckable(true);
  download->setAutoExclusive(true);
  download->setChecked(true);
  auto installer = new PButton("Use my own Mac OS installation CD", pages[1]);
  installer->toggleButton = installer->radio = true;
  installer->setCheckable(true);
  installer->setAutoExclusive(true);
  sourceLayout->addWidget(download);
  sourceLayout->addWidget(
      label("Choose System 7.5.5, Mac OS 8.1, 8.6, Mac OS 9, or Mac OS X.",
            pages[1], "regular", true));
  sourceLayout->addWidget(installer);
  sourceLayout->addWidget(label(
      "Create a blank Mac and install from your ISO, IMG, Toast or CDR image.",
      pages[1], "regular", true));
  sourceLayout->addStretch();
  auto fields = new QVBoxLayout(pages[2]);
  auto editions = new PCombo(pages[2]);
  auto model = new PCombo(pages[2]);
  model->addItem("Power Mac G4", "powerMacG4");
  model->addItem("Power Mac G4 — Mac OS X", "powerMacOSX");
  model->addItem("Power Mac G5 — Mac OS X 10.3.9–10.5", "powerMacG5");
  model->addItem("Quadra 800", "quadra800");
  auto summary = label("", pages[2], "regular", true);
  auto name = new PEdit("Mac OS 9", pages[2]);
  QString lastAutoName = "Mac OS 9";
  bool nameEdited = false;
  QString cd;
  auto chooseCD = button(
      "Choose Installation CD…",
      [&] {
        auto path = QFileDialog::getOpenFileName(
            &d, "Choose your Mac OS installation CD", {},
            "CD images (*.iso *.img *.toast *.cdr)");
        if (!path.isEmpty()) {
          cd = path;
          summary->setText(QFileInfo(path).fileName());
        }
      },
      pages[2]);
  fields->addWidget(label("Name your Mac:", pages[2]));
  fields->addWidget(name);
  fields->addWidget(editions);
  fields->addWidget(model);
  fields->addWidget(chooseCD);
  fields->addWidget(summary);
  fields->addStretch();
  auto ready = new QVBoxLayout(pages[3]);
  ready->addWidget(label("Your Mac is ready", pages[3]));
  auto help = label("", pages[3], "regular", true);
  ready->addWidget(help);
  ready->addStretch();
  auto next = new PButton("Continue", &d, true);
  auto back = button(
      "Back",
      [&] { stack->setCurrentIndex(std::max(0, stack->currentIndex() - 1)); },
      &d);
  auto later = button("Start Later", [&] { d.done(); }, &d);
  auto cancel = button("Cancel", [&] { d.done(); }, &d);
  auto update = [&] {
    int step = stack->currentIndex();
    back->setVisible(step == 1 || step == 2);
    later->setVisible(step == 3);
    cancel->setVisible(!machines.isEmpty());
    next->setEnabled(step != 0 || license->isChecked());
    QString downloadAction = "Download Mac";
    if (step == 2 && !installer->isChecked() && editions->currentIndex() >= 0) {
      const auto entry = editions->currentData().toJsonObject();
      if (QFileInfo(Library::cacheFile(entry)).size() > 0)
        downloadAction = "Resume Download";
    }
    next->setText(
        step < 2    ? "Continue"
        : step == 3 ? (installer->isChecked() ? "Start Installer" : "Start Mac")
                    : (installer->isChecked() ? "Create Mac" : downloadAction));
    heading->setText(
        QString("Step %1 of 4 · Your first classic Mac").arg(step + 1));
  };
  buttonRow(v, {cancel, back, later, next});
  connect(name, &PEdit::textEdited, &d, [&](const QString &) {
    const auto trimmed = name->text().trimmed();
    nameEdited = !trimmed.isEmpty() && trimmed != lastAutoName;
  });
  connect(license, &PButton::toggled, &d, update);
  connect(stack, &QStackedWidget::currentChanged, &d, update);
  connect(model, qOverload<int>(&QComboBox::currentIndexChanged), &d,
          [&](int) {
            if (!installer->isChecked())
              return;
            const auto fam = model->currentData().toString();
            const QString defName = fam == "quadra800"    ? "Quadra 800"
                                    : fam == "powerMacOSX" ? "Mac OS X"
                                    : fam == "powerMacG5"  ? "Power Mac G5"
                                                           : "Mac OS 9";
            if (!nameEdited || name->text().trimmed().isEmpty()) {
              lastAutoName = defName;
              name->setText(defName);
              nameEdited = false;
            }
          });
  connect(editions, qOverload<int>(&QComboBox::currentIndexChanged), &d,
          [&](int i) {
            if (i < 0)
              return;
            auto entry = editions->itemData(i).toJsonObject();
            const auto title = Library::displayTitle(entry);
            if (!nameEdited || name->text().trimmed().isEmpty()) {
              lastAutoName = title;
              name->setText(title);
              nameEdited = false;
            }
            summary->setText(Library::cleanSummary(entry));
            update();
          });
  connect(next, &PButton::clicked, &d, [&] {
    try {
      int step = stack->currentIndex();
      if (step == 0) {
        if (license->isChecked())
          stack->setCurrentIndex(1);
      } else if (step == 1) {
        bool useInstaller = installer->isChecked();
        editions->setVisible(!useInstaller);
        model->setVisible(useInstaller);
        chooseCD->setVisible(useInstaller);
        summary->setText("");
        if (!useInstaller) {
          auto rows = loadCatalog();
          editions->clear();
          QMap<QString, QJsonObject> newest;
          for (auto row : rows) {
            auto e = row.toObject();
            if (e.value("machineFamily").toString("powerMacG4") ==
                    "powerMac7500" ||
                !Model::supportedVersion(e["minimumAppVersion"].toString()))
              continue;
            auto key = e["id"].toString();
            auto match = QRegularExpression("^(.*)-v(\\d+)$").match(key);
            auto base = match.hasMatch() ? match.captured(1) : key;
            if (!newest.contains(base) ||
                match.captured(2).toInt() >
                    newest[base]["id"].toString().section("-v", -1).toInt())
              newest[base] = e;
          }
          auto editionRank = [](const QJsonObject &e) {
            const auto fam = e.value("machineFamily").toString("powerMacG4");
            const auto id = e["id"].toString().toLower();
            const auto text =
                (id + " " + e["name"].toString()).toLower();
            if (id.startsWith("os922-mega-deluxe"))
              return 0;
            if (id.startsWith("os922-superdeluxe"))
              return 1;
            if (fam == "powerMacOSX" || text.contains("os x") ||
                text.contains("osx"))
              return 3;
            if (text.contains("os 9") || text.contains("os9"))
              return 2;
            if (text.contains("os 8") || text.contains("os8"))
              return 4;
            if (text.contains("system 7") || text.contains("7."))
              return 5;
            return 6;
          };
          auto ordered = newest.values();
          std::stable_sort(
              ordered.begin(), ordered.end(),
              [&](const QJsonObject &a, const QJsonObject &b) {
                const int ra = editionRank(a), rb = editionRank(b);
                if (ra != rb)
                  return ra < rb;
                return Library::displayTitle(a) < Library::displayTitle(b);
              });
          for (const auto &e : ordered)
            editions->addItem(Library::displayTitle(e), QVariant::fromValue(e));
          if (editions->count() == 0)
            fail("The Library has no compatible editions.");
          auto entry = editions->currentData().toJsonObject();
          const auto title = Library::displayTitle(entry);
          if (!nameEdited || name->text().trimmed().isEmpty()) {
            lastAutoName = title;
            name->setText(title);
            nameEdited = false;
          }
          summary->setText(Library::cleanSummary(entry));
        } else {
          if (!cd.isEmpty())
            summary->setText(QFileInfo(cd).fileName());
          const auto fam = model->currentData().toString();
          const QString defName = fam == "quadra800"    ? "Quadra 800"
                                  : fam == "powerMacOSX" ? "Mac OS X"
                                  : fam == "powerMacG5"  ? "Power Mac G5"
                                                         : "Mac OS 9";
          if (!nameEdited || name->text().trimmed().isEmpty()) {
            lastAutoName = defName;
            name->setText(defName);
            nameEdited = false;
          }
        }
        stack->setCurrentIndex(2);
      } else if (step == 2) {
        const auto cleanName = Model::sanitizedName(name->text());
        if (cleanName.isEmpty())
          fail("Enter a name for this Mac.");
        if (installer->isChecked()) {
          if (cd.isEmpty())
            fail("Choose your Mac OS installation CD image first.");
          const auto newFamily = model->currentData().toString();
          auto m = background<Model::Machine>(
              &d, "Creating your Mac",
              [=](std::atomic_bool &, Library::Progress) {
                return Model::createMachine(cleanName, newFamily,
                                            newFamily == "quadra800" ? 2 : 32,
                                            Model::documents(), cd);
              },
              false);
          registerMachine(m);
          if (Model::isOSXFamily(newFamily)) {
            help->setText(
                "Start the installer. Inside Mac OS X Installer, open "
                "Utilities → Disk Utility, erase the blank hard disk as "
                "Mac OS Extended with an Apple Partition Map scheme, then "
                "install Mac OS X. After installation, shut down, eject the "
                "CD in Media, then start your Mac.");
          } else {
            help->setText("Start the installer. Inside Mac OS, initialize the "
                          "blank hard disk with the CD's disk utility, then run "
                          "Installer. On Power Mac, turn off Update Apple Hard "
                          "Disk Drivers in Options. After installation, shut "
                          "down, eject the CD in Media, then start your Mac.");
          }
        } else {
          install(editions->currentData().toJsonObject(), cleanName);
          help->setText("Everything is in place. Start your Mac to go straight "
                        "to the classic desktop.");
        }
        stack->setCurrentIndex(3);
      } else {
        startSelected();
        d.done();
      }
    } catch (const std::exception &e) {
      problem(&d, e.what());
    }
  });
  update();
  d.exec();
  render();
}
QJsonObject App::evidence() const {
  QJsonArray rows;
  for (auto m : machines)
    rows.append(QJsonObject{{"id", m.id()},
                            {"name", m.name()},
                            {"folder", m.folder},
                            {"config", m.config},
                            {"running", engines.contains(m.id())}});
  QJsonArray displays;
  for (auto e : engines) {
    auto w = guests.value(e->machine.id());
    if (!w)
      continue;
    auto view = w->findChild<GuestView *>();
    if (!view)
      continue;
    const auto image = view->screenRect();
    const auto origin = view->mapTo(w, QPoint());
    displays.append(QJsonObject{
        {"engineProcessId", qint64(e->processId())},
        {"name", e->machine.name()}, {"windowWidth", w->width()}, {"windowHeight", w->height()},
        {"viewportWidth", view->width()}, {"viewportHeight", view->height()},
        {"displayViewportWidth", view->displayViewport().width()},
        {"displayViewportHeight", view->displayViewport().height()},
        {"viewX", origin.x()}, {"viewY", origin.y()},
        {"frameWidth", e->vnc.frame.width()}, {"frameHeight", e->vnc.frame.height()},
        {"desiredWidth", view->desiredSize().width()}, {"desiredHeight", view->desiredSize().height()},
        {"requestedWidth", e->vnc.lastRequestedSize.width()}, {"requestedHeight", e->vnc.lastRequestedSize.height()},
        {"scale", w->devicePixelRatioF()}, {"followsWindow", view->followsWindow},
        {"resizeSupported", e->vnc.desktopResizeSupported}, {"resizeResult", e->vnc.desktopResizeResult},
        {"fitWindow", view->fitWindow}, {"pixelZoom", view->pixelZoom},
        {"imageX", image.x()}, {"imageY", image.y()}, {"imageWidth", image.width()}, {"imageHeight", image.height()},
        {"captured", view->captured}, {"relative", e->vnc.relative},
        {"resizeNotice", view->resizeNotice}, {"engineLog", e->log}});
  }
  QJsonObject result = {{"frontend", "native-qt-cpp"},
          {"processId", qint64(QCoreApplication::applicationPid())},
          {"version", CLASSICMAC_VERSION},
          {"machines", rows},
          {"width", width()},
          {"height", height()},
          {"shaded", shaded},
          {"scale", devicePixelRatioF()},
          {"electron", false},
          {"webview", false}, {"displays", displays}};
#ifdef Q_OS_WIN
  const auto hwnd = reinterpret_cast<HWND>(winId());
  result["windowsDpi"] = int(GetDpiForWindow(hwnd));
  result["windowsScale"] = GetDpiForWindow(hwnd) / 96.0;
  result["uiPixelZoom"] = devicePixelRatioF();
  result["perMonitorV2"] = bool(AreDpiAwarenessContextsEqual(
      GetWindowDpiAwarenessContext(hwnd), DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2));
  RECT client;
  if (GetClientRect(hwnd, &client)) {
    result["windowsClientWidth"] = int(client.right - client.left);
    result["windowsClientHeight"] = int(client.bottom - client.top);
  }
#endif
  return result;
}
