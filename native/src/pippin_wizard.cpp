#include "app.h"
#include "pippin.h"
#include "transfer_meter.h"
#include <QDir>
#include <QElapsedTimer>
#include <QFileDialog>
#include <QFileInfo>
#include <QGridLayout>
#include <QListWidget>
#include <QPointer>
#include <QStackedWidget>
#include <QtConcurrent>

using Model::fail;
using namespace Platinum;

void App::showPippinControls(Engine *e, QWidget *parent) {
  if (!e || e->machine.family() != QLatin1String("pippin"))
    return;
  PDialog d(e->machine.name() + " Controls", {560, 480}, parent ? parent : this);
  d.setObjectName("pippinLiveControlsDialog");
  auto *v = dialogLayout(&d);
  v->addWidget(label(
      "Changes apply immediately to keyboard and connected controllers.", &d,
      "small", true));

  const Pippin::Controls initial =
      Pippin::Controls::fromJson(e->machine.config["pippinControls"].toObject());
  auto *editor = new Pippin::ControlsWidget(initial, &d);
  v->addWidget(editor, 1);

  connect(editor, &Pippin::ControlsWidget::controlsChanged, &d,
          [this, guard = QPointer<Engine>(e)](const Pippin::Controls &next) {
            if (!guard)
              return;
            guard->machine.config["pippinControls"] = next.toJson();
            Model::writeJSON(guard->machine.folder + "/config.json",
                             guard->machine.config);
            for (auto &m : machines) {
              if (m.id() == guard->machine.id()) {
                m.config = guard->machine.config;
                break;
              }
            }
            if (auto *pw = guests.value(guard->machine.id())) {
              if (auto *gv = pw->findChild<GuestView *>())
                gv->setPippinControls(next);
            }
          });

  buttonRow(v, {button("Done", [&] { d.done(); }, &d, true)});
  d.exec();
}

void App::showPippinWizard(QWidget *parent) {
  static QPointer<PDialog> existingWizard;
  if (existingWizard) {
    existingWizard->show();
    existingWizard->raise();
    existingWizard->activateWindow();
    return;
  }

  PDialog d("Apple / Bandai Pippin Setup", {680, 580}, parent ? parent : this);
  d.setObjectName("pippinWizardDialog");
  d.growable = true;
  d.setMinimumSize(620, 520);
  existingWizard = &d;

  auto *outer = dialogLayout(&d);

  // Header
  auto *headerRow = new QHBoxLayout;
  headerRow->setSpacing(12);
  auto *iconLbl = new QLabel(&d);
  iconLbl->setFixedSize(36, 36);
  iconLbl->setPixmap(QPixmap::fromImage(
      cachedIcon(":/apple_pippin-32.png")
          .scaled(32, 32, Qt::KeepAspectRatio, Qt::FastTransformation)));
  headerRow->addWidget(iconLbl, 0, Qt::AlignTop);
  auto *headerCol = new QVBoxLayout;
  headerCol->setSpacing(2);
  auto *headerTitle = label("Set Up Apple / Bandai Pippin", &d, "system", true);
  headerTitle->setObjectName("pippinWizardTitle");
  auto *headerSub = label(
      "Step 1 of 5 · Archive.org ROM, game library, console & controls", &d,
      "small", true);
  headerSub->ink = 0xff555555;
  headerCol->addWidget(headerTitle);
  headerCol->addWidget(headerSub);
  headerRow->addLayout(headerCol, 1);
  outer->addLayout(headerRow);

  auto *crumbLbl = label(
      "1. Notice  ·  2. Boot ROM  ·  3. Game & Settings  ·  4. Controls  ·  5. Finish",
      &d, "small", true);
  crumbLbl->ink = 0xff555555;
  outer->addWidget(crumbLbl);

  auto *stack = new QStackedWidget(&d);
  outer->addWidget(stack, 1);

  auto *errorLbl = label("", &d, "small", true);
  errorLbl->ink = 0xffaa0000;
  errorLbl->hide();
  outer->addWidget(errorLbl);

  auto setError = [&](const QString &msg) {
    if (msg.isEmpty()) {
      errorLbl->setText({});
      errorLbl->hide();
    } else {
      errorLbl->setText(msg);
      errorLbl->show();
    }
  };

  // Wizard state
  QString romPath;
  QString romLabel = QStringLiteral("No 4 MB Pippin Boot ROM Installed Yet");
  bool romValid = false;
  QString saveFolder = Model::documents();
  QString localDiscPath;
  QList<Pippin::GameEntry> gameEntries;
  bool catalogLoaded = false;
  bool catalogLoading = false;
  bool nameEdited = false;
  bool videoEdited = false;
  bool downloadingRom = false;
  bool creating = false;
  bool ready = false;
  QString createdMachineId;
  std::atomic_bool romCancel{false};
  std::atomic_bool createCancel{false};
  QFutureWatcher<QString> romWatcher;
  QFutureWatcher<QList<Pippin::GameEntry>> catalogWatcher;
  QFutureWatcher<Model::Machine> createWatcher;

  // Detect existing shared ROM
  {
    const QString sharedRom = Model::pippinROMPath();
    const QFileInfo fi(sharedRom);
    if (fi.isFile() && fi.size() == 4194304) {
      romPath = sharedRom;
      romValid = true;
      romLabel = QStringLiteral("Pippin Boot ROM (4 MB) — Verified");
    }
  }

  // ---------------- Page 0: Notice ----------------
  auto *page0 = new QWidget(stack);
  auto *p0 = new QVBoxLayout(page0);
  p0->setContentsMargins(0, 4, 0, 4);
  p0->setSpacing(10);
  p0->addWidget(label(
      "This wizard creates an Apple / Bandai Pippin console with the 4 MB Kinka "
      "boot ROM, an optional game or software disc, and keyboard/controller mappings.",
      page0, "regular", true));
  auto *noticeGroup = new PGroup("Copyright & Software License Notice", page0);
  auto *ng = new QVBoxLayout(noticeGroup);
  ng->setContentsMargins(12, 24, 12, 12);
  ng->setSpacing(6);
  ng->addWidget(label("Boot Firmware (Kinka 1.3)", noticeGroup, "system"));
  ng->addWidget(label(
      "The Apple / Bandai Pippin boot ROM (Kinka 1.3, 1996) is copyrighted firmware "
      "owned by Apple Inc. and Bandai Co., Ltd. ClassicMac does not bundle or "
      "redistribute firmware; when requested, it downloads directly from the Internet "
      "Archive (archive.org) and verifies SHA-256.",
      noticeGroup, "small", true));
  ng->addWidget(label("Pippin Game & Software Discs", noticeGroup, "system"));
  ng->addWidget(label(
      "Pippin CD titles remain copyrighted works of their respective publishers and "
      "authors. ClassicMac does not host or redistribute game discs. Selecting a title "
      "downloads directly from Archive.org over HTTPS, verifies SHA-1 and CRC-32 "
      "checksums, and converts raw 2352-byte CD images into 2048-byte ISOs.",
      noticeGroup, "small", true));
  p0->addWidget(noticeGroup);
  auto *ackCheck = new PButton(
      "I understand these copyright notices and confirm I am responsible for my "
      "legal right to use the Pippin boot ROM and any downloaded software discs.",
      page0);
  ackCheck->setObjectName("pippinWizardAck");
  ackCheck->toggleButton = true;
  ackCheck->setCheckable(true);
  p0->addWidget(ackCheck);
  p0->addStretch();
  stack->addWidget(page0);

  // ---------------- Page 1: Boot ROM ----------------
  auto *page1 = new QWidget(stack);
  auto *p1 = new QVBoxLayout(page1);
  p1->setContentsMargins(0, 4, 0, 4);
  p1->setSpacing(10);
  p1->addWidget(label(
      "Pippin requires a 4 MB Kinka boot ROM (saved in ClassicMac's ROMs folder "
      "so you only need to set it up once).",
      page1, "regular", true));
  auto *romGroup = new PGroup("Boot ROM Status", page1);
  auto *rg = new QVBoxLayout(romGroup);
  rg->setContentsMargins(12, 24, 12, 12);
  rg->setSpacing(8);
  auto *romStatusTitle = label(romLabel, romGroup, "system", true);
  auto *romStatusPath = label(
      romValid ? QDir::toNativeSeparators(romPath)
               : QDir::toNativeSeparators(Model::pippinROMPath()),
      romGroup, "small", true);
  romStatusPath->ink = 0xff555555;
  rg->addWidget(romStatusTitle);
  rg->addWidget(romStatusPath);
  auto *romBtnRow = new QHBoxLayout;
  romBtnRow->setSpacing(8);
  auto *dlRomBtn = new PButton(
      romValid ? "Re-download Kinka 1.3…" : "Download Kinka 1.3 ROM (Archive.org)",
      romGroup, !romValid);
  dlRomBtn->setObjectName("pippinWizardDownloadRom");
  auto *localRomBtn = button("Choose Local ROM…", nullptr, romGroup);
  romBtnRow->addWidget(dlRomBtn);
  romBtnRow->addWidget(localRomBtn);
  romBtnRow->addStretch();
  rg->addLayout(romBtnRow);
  p1->addWidget(romGroup);
  auto *romProgLabel = label("", page1, "small", true);
  auto *romProgBar = new PProgress(page1);
  romProgLabel->hide();
  romProgBar->hide();
  p1->addWidget(romProgLabel);
  p1->addWidget(romProgBar);
  p1->addStretch();
  stack->addWidget(page1);

  // ---------------- Page 2: Game & Console Settings ----------------
  auto *page2 = new QWidget(stack);
  auto *p2 = new QVBoxLayout(page2);
  p2->setContentsMargins(0, 2, 0, 2);
  p2->setSpacing(8);

  auto *srcRow = new QHBoxLayout;
  srcRow->setSpacing(8);
  srcRow->addWidget(label("Disc source:", page2, "small"));
  auto *srcCombo = new PCombo(page2);
  srcCombo->setObjectName("pippinWizardDiscSource");
  srcCombo->addItem("Download from Archive.org", "archiveOrg");
  srcCombo->addItem("Use Local Disc Image (.iso / .bin / .cue)", "localFile");
  srcCombo->addItem("Start Without a Disc", "none");
  srcRow->addWidget(srcCombo, 1);
  auto *refreshGamesBtn = new PButton("Refresh", page2);
  srcRow->addWidget(refreshGamesBtn);
  p2->addLayout(srcRow);

  // Archive panel
  auto *archivePane = new QWidget(page2);
  auto *ap = new QVBoxLayout(archivePane);
  ap->setContentsMargins(0, 0, 0, 0);
  ap->setSpacing(6);
  auto *filterRow = new QHBoxLayout;
  filterRow->setSpacing(6);
  auto *gameSearch = new PEdit({}, archivePane);
  gameSearch->setPlaceholderText("Search Pippin games, software, region…");
  auto *regionCombo = new PCombo(archivePane);
  regionCombo->addItems({"All Regions", "USA", "Japan", "Europe", "Other"});
  filterRow->addWidget(gameSearch, 1);
  filterRow->addWidget(regionCombo);
  ap->addLayout(filterRow);

  auto *gameLoadingLbl =
      label("Loading Apple / Bandai Pippin disc catalog from archive.org…",
            archivePane, "small", true);
  auto *gameLoadingBar = new PProgress(archivePane);
  gameLoadingBar->setValue(-1);
  gameLoadingLbl->hide();
  gameLoadingBar->hide();
  ap->addWidget(gameLoadingLbl);
  ap->addWidget(gameLoadingBar);

  auto *gameList = new QListWidget(archivePane);
  gameList->setObjectName("pippinWizardGameList");
  gameList->setFrameShape(QFrame::Box);
  gameList->setLineWidth(1);
  gameList->setMinimumHeight(130);
  ap->addWidget(gameList, 1);

  auto *gameInfoLbl = label("", archivePane, "small", true);
  gameInfoLbl->ink = 0xff555555;
  ap->addWidget(gameInfoLbl);
  p2->addWidget(archivePane, 1);

  // Local panel
  auto *localPane = new QWidget(page2);
  auto *lp = new QVBoxLayout(localPane);
  lp->setContentsMargins(0, 0, 0, 0);
  auto *localGroup = new PGroup("Local Pippin Disc Image", localPane);
  auto *lg = new QVBoxLayout(localGroup);
  lg->setContentsMargins(12, 24, 12, 12);
  lg->setSpacing(8);
  auto *localPathRow = new QHBoxLayout;
  auto *localDiscLbl = label("No disc image selected", localGroup, "small", true);
  auto *chooseDiscBtn = button("Choose Disc…", nullptr, localGroup);
  localPathRow->addWidget(localDiscLbl, 1);
  localPathRow->addWidget(chooseDiscBtn);
  lg->addLayout(localPathRow);
  lg->addWidget(label(
      "Supports .iso, .img, .toast, .cdr, .bin, and .cue. Raw 2352-byte Mode 1/2 "
      ".bin/.cue files are automatically converted to a 2048-byte .iso.",
      localGroup, "small", true));
  lp->addWidget(localGroup);
  lp->addStretch();
  localPane->hide();
  p2->addWidget(localPane);

  // No disc panel
  auto *nonePane = new QWidget(page2);
  auto *np = new QVBoxLayout(nonePane);
  np->setContentsMargins(0, 0, 0, 0);
  auto *noneGroup = new PGroup("No Disc Selected", nonePane);
  auto *npg = new QVBoxLayout(noneGroup);
  npg->setContentsMargins(12, 24, 12, 12);
  npg->addWidget(label(
      "Your Pippin console will start cleanly to the animated Insert CD splash "
      "screen. You can attach or download a game disc later from Media.",
      noneGroup, "small", true));
  np->addWidget(noneGroup);
  np->addStretch();
  nonePane->hide();
  p2->addWidget(nonePane);

  // Console settings
  auto *settingsGroup = new PGroup("Console Settings", page2);
  auto *sg = new QGridLayout(settingsGroup);
  sg->setContentsMargins(12, 22, 12, 10);
  sg->setHorizontalSpacing(8);
  sg->setVerticalSpacing(6);
  auto *nameEdit = new PEdit("Apple Pippin", settingsGroup);
  nameEdit->setObjectName("pippinWizardName");
  auto *ramCombo = new PCombo(settingsGroup);
  for (int mb : {5, 6, 8, 13, 16})
    ramCombo->addItem(
        mb == 13 ? QStringLiteral("13 MB (Default)") : QString("%1 MB").arg(mb),
        mb);
  ramCombo->setCurrentIndex(ramCombo->findData(13));
  auto *videoCombo = new PCombo(settingsGroup);
  videoCombo->addItem("NTSC (640 × 480)", "ntsc");
  videoCombo->addItem("PAL (640 × 512)", "pal");
  videoCombo->addItem("VGA (640 × 480)", "vga");
  auto *folderRow = new QHBoxLayout;
  auto *folderLbl = label(QFileInfo(saveFolder).fileName(), settingsGroup, "small");
  folderLbl->setToolTip(QDir::toNativeSeparators(saveFolder));
  auto *chooseFolderBtn = button("Choose…", nullptr, settingsGroup);
  folderRow->addWidget(folderLbl, 1);
  folderRow->addWidget(chooseFolderBtn);
  sg->addWidget(label("Name:", settingsGroup, "small"), 0, 0);
  sg->addWidget(nameEdit, 0, 1);
  sg->addWidget(label("Memory:", settingsGroup, "small"), 0, 2);
  sg->addWidget(ramCombo, 0, 3);
  sg->addWidget(label("Video:", settingsGroup, "small"), 1, 0);
  sg->addWidget(videoCombo, 1, 1);
  sg->addWidget(label("Save in:", settingsGroup, "small"), 1, 2);
  sg->addLayout(folderRow, 1, 3);
  sg->setColumnStretch(1, 2);
  sg->setColumnStretch(3, 1);
  p2->addWidget(settingsGroup);
  stack->addWidget(page2);

  // ---------------- Page 3: Controls ----------------
  auto *page3 = new QWidget(stack);
  auto *p3 = new QVBoxLayout(page3);
  p3->setContentsMargins(0, 4, 0, 4);
  p3->setSpacing(8);
  p3->addWidget(label(
      "Review or customize keyboard and USB/Bluetooth controller bindings for "
      "AppleJack. You can also adjust these anytime while playing via Controls….",
      page3, "small", true));
  auto *controlsEditor =
      new Pippin::ControlsWidget(Pippin::Controls::defaultConfig(), page3);
  p3->addWidget(controlsEditor, 1);
  stack->addWidget(page3);

  // ---------------- Page 4: Progress / Ready ----------------
  auto *page4 = new QWidget(stack);
  auto *p4 = new QVBoxLayout(page4);
  p4->setContentsMargins(0, 8, 0, 8);
  p4->setSpacing(10);
  auto *progTitle = label("Preparing your Pippin console…", page4, "system", true);
  auto *progBar = new PProgress(page4);
  auto *progDetail = label("", page4, "small", true);
  auto *progHint = label(
      "Partial Archive.org downloads are cached so you can resume if canceled.",
      page4, "small", true);
  progHint->ink = 0xff555555;
  p4->addWidget(progTitle);
  p4->addWidget(progBar);
  p4->addWidget(progDetail);
  p4->addWidget(progHint);

  auto *readyGroup = new PGroup("Ready to Play", page4);
  auto *rgl = new QVBoxLayout(readyGroup);
  rgl->setContentsMargins(12, 24, 12, 12);
  rgl->setSpacing(6);
  auto *readySummary = label("", readyGroup, "small", true);
  rgl->addWidget(readySummary);
  readyGroup->hide();
  p4->addWidget(readyGroup);
  auto *readyNote = label(
      "Click Start Pippin to power on your console now, or Done to keep it in "
      "your ClassicMac library.",
      page4, "regular", true);
  readyNote->hide();
  p4->addWidget(readyNote);
  p4->addStretch();
  stack->addWidget(page4);

  // ---------------- Footer Navigation ----------------
  auto *cancelBtn = new PButton("Cancel", &d);
  cancelBtn->setObjectName("pippinWizardCancel");
  auto *backBtn = new PButton("← Back", &d);
  backBtn->setObjectName("pippinWizardBack");
  auto *nextBtn = new PButton("Continue →", &d, true);
  nextBtn->setObjectName("pippinWizardNext");
  auto *startBtn = new PButton("Start Pippin", &d, true);
  startBtn->setObjectName("pippinWizardStart");
  startBtn->hide();
  buttonRow(outer, {cancelBtn, backBtn, nextBtn, startBtn});

  auto selectedGameEntry = [&]() -> std::optional<Pippin::GameEntry> {
    auto *item = gameList->currentItem();
    if (!item)
      return std::nullopt;
    const QString id = item->data(Qt::UserRole).toString();
    for (const auto &g : gameEntries)
      if (g.id == id)
        return g;
    return std::nullopt;
  };

  auto updateButtons = [&] {
    const int idx = stack->currentIndex();
    const QString titles[5] = {
        "Set Up Apple / Bandai Pippin",
        "Pippin Boot ROM (4 MB)",
        "Choose a Pippin Game & Settings",
        "Keyboard & Controller Mapping",
        ready ? "Apple Pippin is Ready!" : "Preparing Your Pippin Console",
    };
    headerTitle->setText(titles[idx]);
    headerSub->setText(QString("Step %1 of 5 · Archive.org ROM, game library, console & controls")
                           .arg(idx + 1));

    if (idx == 4) {
      if (creating) {
        cancelBtn->setText("Cancel");
        cancelBtn->show();
        cancelBtn->setEnabled(true);
        backBtn->hide();
        nextBtn->hide();
        startBtn->hide();
      } else if (ready) {
        cancelBtn->setText("Done");
        cancelBtn->show();
        cancelBtn->setEnabled(true);
        backBtn->hide();
        nextBtn->hide();
        startBtn->show();
      } else {
        cancelBtn->setText("Close");
        cancelBtn->show();
        cancelBtn->setEnabled(true);
        backBtn->show();
        backBtn->setEnabled(true);
        nextBtn->hide();
        startBtn->hide();
      }
      return;
    }

    startBtn->hide();
    nextBtn->show();
    cancelBtn->setText("Cancel");
    cancelBtn->setEnabled(!downloadingRom);
    backBtn->setVisible(idx > 0);
    backBtn->setEnabled(!downloadingRom);

    if (idx == 0) {
      nextBtn->setText("Continue →");
      nextBtn->setEnabled(ackCheck->isChecked());
    } else if (idx == 1) {
      nextBtn->setText("Continue →");
      nextBtn->setEnabled(romValid && !downloadingRom);
    } else if (idx == 2) {
      nextBtn->setText("Continue →");
      const bool validName = !Model::sanitizedName(nameEdit->text()).isEmpty();
      const QString src = srcCombo->currentData().toString();
      const bool discOk = src == "none" ||
                          (src == "localFile" && !localDiscPath.isEmpty()) ||
                          (src == "archiveOrg" && selectedGameEntry().has_value());
      nextBtn->setEnabled(validName && discOk);
    } else if (idx == 3) {
      const auto g = selectedGameEntry();
      const bool cached = g && g->isInstalledLocally();
      nextBtn->setText(
          (srcCombo->currentData().toString() == "archiveOrg" && !cached)
              ? "Download & Create"
              : "Create Pippin");
      nextBtn->setEnabled(true);
    }
  };

  auto rebuildGameList = [&] {
    const QString prevId =
        gameList->currentItem()
            ? gameList->currentItem()->data(Qt::UserRole).toString()
            : QString();
    QSignalBlocker blk(gameList);
    gameList->clear();
    const QString q = gameSearch->text();
    const QString reg = regionCombo->currentText();
    int selRow = 0;
    for (const auto &g : gameEntries) {
      if (!g.matches(q, reg))
        continue;
      const double mb = double(g.archiveBytes) / 1048576.0;
      const QString sizeStr =
          QString::number(mb, 'f', mb >= 100.0 ? 0 : 1) + " MB";
      const QString rowText =
          g.displayName +
          QString("  [%1 · %2 · %3%4]")
              .arg(g.region, g.sourceLabel, sizeStr,
                   g.isInstalledLocally() ? QStringLiteral(" · Ready")
                                          : QString());
      auto *item = new QListWidgetItem(rowText, gameList);
      item->setData(Qt::UserRole, g.id);
      if (g.id == prevId)
        selRow = gameList->count() - 1;
    }
    if (gameList->count() > 0)
      gameList->setCurrentRow(selRow);
    if (const auto g = selectedGameEntry()) {
      const double mb = double(g->archiveBytes) / 1048576.0;
      gameInfoLbl->setText(
          QString("%1 · %2 MB ZIP on archive.org → converted to 2048-byte ISO in Media.")
              .arg(g->sourceLabel)
              .arg(mb, 0, 'f', 1));
      if (!nameEdited)
        nameEdit->setText(g->displayName);
      if (!videoEdited)
        videoCombo->setCurrentIndex(
            std::max(0, videoCombo->findData(g->suggestedVideoOut)));
    } else {
      gameInfoLbl->setText(
          catalogLoading ? QStringLiteral("Loading games from archive.org…")
                         : QStringLiteral("No matching Pippin discs."));
    }
    updateButtons();
  };

  auto loadCatalog = [&](bool force) {
    if (catalogLoading || (catalogLoaded && !force))
      return;
    catalogLoading = true;
    setError({});
    gameLoadingLbl->show();
    gameLoadingBar->show();
    refreshGamesBtn->setEnabled(false);
    catalogWatcher.setFuture(QtConcurrent::run([]() -> QList<Pippin::GameEntry> {
      std::atomic_bool dummyCancel{false};
      return Pippin::fetchGameCatalog(dummyCancel);
    }));
  };

  connect(&catalogWatcher, &QFutureWatcher<QList<Pippin::GameEntry>>::finished, &d,
          [&] {
            catalogLoading = false;
            gameLoadingLbl->hide();
            gameLoadingBar->hide();
            refreshGamesBtn->setEnabled(true);
            try {
              gameEntries = catalogWatcher.result();
              catalogLoaded = true;
            } catch (const std::exception &e) {
              setError(QString::fromUtf8(e.what()));
            }
            rebuildGameList();
          });

  connect(ackCheck, &PButton::toggled, &d, [&](bool) { updateButtons(); });

  connect(localRomBtn, &PButton::clicked, &d, [&] {
    const QString path = QFileDialog::getOpenFileName(
        &d, "Choose a 4 MB Pippin Kinka Boot ROM", {},
        "Pippin ROMs (*.rom *.bin);;All files (*)");
    if (path.isEmpty())
      return;
    const QFileInfo fi(path);
    if (!fi.isFile() || fi.size() != 4194304) {
      setError("Pippin boot ROMs must be exactly 4 MB (4,194,304 bytes).");
      return;
    }
    setError({});
    romPath = path;
    romValid = true;
    romLabel = QStringLiteral("Pippin Boot ROM (4 MB) — Verified");
    romStatusTitle->setText(romLabel);
    romStatusPath->setText(QDir::toNativeSeparators(romPath));
    updateButtons();
  });

  connect(dlRomBtn, &PButton::clicked, &d, [&] {
    if (downloadingRom)
      return;
    setError({});
    downloadingRom = true;
    romCancel = false;
    dlRomBtn->setEnabled(false);
    localRomBtn->setEnabled(false);
    romProgLabel->setText("Connecting to archive.org…");
    romProgLabel->show();
    romProgBar->setValue(-1);
    romProgBar->show();
    updateButtons();

    auto *dlgPtr = &d;
    std::atomic_bool *romCancelPtr = &romCancel;
    auto prog = [dlgPtr, romProgLabel, romProgBar, romCancelPtr](
                    QString phase, qint64 complete, qint64 total) {
      QMetaObject::invokeMethod(
          dlgPtr,
          [dlgPtr, romProgLabel, romProgBar, romCancelPtr, phase, complete,
           total] {
            if (*romCancelPtr)
              return;
            Q_UNUSED(dlgPtr);
            if (total > 0 && phase.startsWith("Downloading")) {
              romProgLabel->setText(
                  QString("%1… (%2%)").arg(phase).arg(complete * 100 / total));
              romProgBar->setValue(double(complete) / total);
            } else {
              romProgLabel->setText(phase + "…");
              romProgBar->setValue(-1);
            }
          },
          Qt::QueuedConnection);
    };

    romWatcher.setFuture(QtConcurrent::run([romCancelPtr, prog]() -> QString {
      try {
        return Library::downloadPippinROM(*romCancelPtr, prog);
      } catch (const std::exception &e) {
        return QStringLiteral("ERR:") + QString::fromUtf8(e.what());
      }
    }));
  });

  connect(&romWatcher, &QFutureWatcher<QString>::finished, &d, [&] {
    downloadingRom = false;
    dlRomBtn->setEnabled(true);
    localRomBtn->setEnabled(true);
    romProgLabel->hide();
    romProgBar->hide();
    const QString out = romWatcher.result();
    if (out.startsWith("ERR:")) {
      setError(out.mid(4));
    } else {
      setError({});
      romPath = out;
      romValid = true;
      romLabel = QStringLiteral("Pippin Kinka 1.3 (4 MB) — Verified");
      romStatusTitle->setText(romLabel);
      romStatusPath->setText(QDir::toNativeSeparators(romPath));
      dlRomBtn->setText("Re-download Kinka 1.3…");
    }
    updateButtons();
  });

  connect(srcCombo, qOverload<int>(&QComboBox::currentIndexChanged), &d,
          [&](int) {
            const QString s = srcCombo->currentData().toString();
            archivePane->setVisible(s == "archiveOrg");
            localPane->setVisible(s == "localFile");
            nonePane->setVisible(s == "none");
            refreshGamesBtn->setVisible(s == "archiveOrg");
            if (s == "none" && !nameEdited)
              nameEdit->setText("Apple Pippin");
            updateButtons();
          });
  connect(refreshGamesBtn, &PButton::clicked, &d, [&] { loadCatalog(true); });
  connect(gameSearch, &PEdit::textChanged, &d,
          [&](const QString &) { rebuildGameList(); });
  connect(regionCombo, qOverload<int>(&QComboBox::currentIndexChanged), &d,
          [&](int) { rebuildGameList(); });
  connect(gameList, &QListWidget::currentRowChanged, &d, [&](int) {
    if (const auto g = selectedGameEntry()) {
      const double mb = double(g->archiveBytes) / 1048576.0;
      gameInfoLbl->setText(
          QString("%1 · %2 MB ZIP on archive.org → converted to 2048-byte ISO in Media.")
              .arg(g->sourceLabel)
              .arg(mb, 0, 'f', 1));
      if (!nameEdited)
        nameEdit->setText(g->displayName);
      if (!videoEdited)
        videoCombo->setCurrentIndex(
            std::max(0, videoCombo->findData(g->suggestedVideoOut)));
    }
    updateButtons();
  });
  connect(chooseDiscBtn, &PButton::clicked, &d, [&] {
    const QString path = QFileDialog::getOpenFileName(
        &d, "Choose a Pippin Disc Image", {},
        "Pippin discs (*.iso *.img *.toast *.cdr *.bin *.cue);;All files (*)");
    if (!path.isEmpty()) {
      localDiscPath = path;
      localDiscLbl->setText(QFileInfo(path).fileName());
      localDiscLbl->setToolTip(QDir::toNativeSeparators(path));
      if (!nameEdited)
        nameEdit->setText(QFileInfo(path).completeBaseName());
      updateButtons();
    }
  });
  connect(chooseFolderBtn, &PButton::clicked, &d, [&] {
    const QString dir = QFileDialog::getExistingDirectory(
        &d, "Choose where to save this Pippin console", saveFolder);
    if (!dir.isEmpty()) {
      saveFolder = dir;
      folderLbl->setText(QFileInfo(saveFolder).fileName().isEmpty()
                             ? QDir::toNativeSeparators(saveFolder)
                             : QFileInfo(saveFolder).fileName());
      folderLbl->setToolTip(QDir::toNativeSeparators(saveFolder));
    }
  });
  connect(nameEdit, &PEdit::textEdited, &d,
          [&](const QString &) {
            nameEdited = !nameEdit->text().trimmed().isEmpty();
            updateButtons();
          });
  connect(videoCombo, qOverload<int>(&QComboBox::currentIndexChanged), &d,
          [&](int) { videoEdited = true; });

  auto beginCreation = [&] {
    setError({});
    const QString cleanName = Model::sanitizedName(nameEdit->text());
    if (cleanName.isEmpty()) {
      setError("Enter a name for this Pippin console.");
      return;
    }

    stack->setCurrentIndex(4);
    creating = true;
    ready = false;
    createCancel = false;
    progTitle->show();
    progBar->show();
    progDetail->show();
    progHint->show();
    readyGroup->hide();
    readyNote->hide();
    progTitle->setText("Preparing your Pippin console…");
    progBar->setValue(-1);
    progDetail->setText({});
    updateButtons();

    const QString discSrc = srcCombo->currentData().toString();
    const auto chosenGame = selectedGameEntry();
    const QString chosenLocal = localDiscPath;
    const int chosenRam = ramCombo->currentData().toInt();
    const QString chosenVideo = videoCombo->currentData().toString();
    const QString chosenRom = romPath;
    const QString chosenSaveDir = saveFolder;
    const Pippin::Controls chosenControls = controlsEditor->controls();

    auto *dlgPtr = &d;
    std::atomic_bool *createCancelPtr = &createCancel;
    auto meterPtr = std::make_shared<Transfer::Meter>();
    auto phaseTimer = std::make_shared<QElapsedTimer>();
    phaseTimer->start();
    auto lastPhase = std::make_shared<QString>();
    auto throttle = std::make_shared<QElapsedTimer>();
    throttle->start();

    auto prog = [dlgPtr, progTitle, progBar, progDetail, meterPtr, phaseTimer,
                 lastPhase, throttle,
                 createCancelPtr](QString phase, qint64 complete, qint64 total) {
      if (phase != *lastPhase) {
        *lastPhase = phase;
        phaseTimer->restart();
        meterPtr->reset(total, complete);
      } else if (complete != total && throttle->elapsed() < 100) {
        return;
      }
      throttle->restart();
      QString detail;
      if (total > 0) {
        const double doneMB = double(complete) / 1048576.0;
        const double totMB = double(total) / 1048576.0;
        detail = QString("%1 MB of %2 MB")
                     .arg(doneMB, 0, 'f', 1)
                     .arg(totMB, 0, 'f', 1);
      }
      if (phase == "Downloading") {
        double spd = 0.0, eta = -1.0;
        meterPtr->update(complete, phaseTimer->elapsed() / 1000.0, spd, eta);
        const QString sTxt = Transfer::Meter::formatSpeed(spd);
        const QString eTxt = Transfer::Meter::formatEta(eta);
        if (!sTxt.isEmpty())
          detail += " · " + sTxt;
        if (!eTxt.isEmpty())
          detail += " · " + eTxt;
      }
      QMetaObject::invokeMethod(
          dlgPtr,
          [progTitle, progBar, progDetail, createCancelPtr, phase, complete,
           total, detail] {
            if (*createCancelPtr)
              return;
            progTitle->setText(phase + "…");
            progBar->setValue(total > 0 ? double(complete) / total : -1);
            progDetail->setText(detail);
          },
          Qt::QueuedConnection);
    };

    createWatcher.setFuture(QtConcurrent::run([discSrc, chosenGame, chosenLocal,
                                               chosenRam, chosenVideo, chosenRom,
                                               chosenSaveDir, chosenControls,
                                               cleanName, prog,
                                               createCancelPtr]() -> Model::Machine {
      QString finalCdPath;
      if (discSrc == "archiveOrg") {
        if (!chosenGame)
          fail("Select a Pippin game from the catalog.");
        finalCdPath =
            Pippin::downloadAndExtractGame(*chosenGame, *createCancelPtr, prog);
      } else if (discSrc == "localFile") {
        if (chosenLocal.isEmpty())
          fail("Choose a local Pippin disc image.");
        const QString ext = QFileInfo(chosenLocal).suffix().toLower();
        const QString destIso =
            Pippin::mediaDirectory() + "/" +
            QFileInfo(chosenLocal).completeBaseName() + " (Pippin).iso";
        if (ext == "bin" || ext == "cue")
          finalCdPath = Pippin::convertLocalDisc(chosenLocal, destIso,
                                                 *createCancelPtr, prog);
        else
          finalCdPath = chosenLocal;
      }

      if (*createCancelPtr)
        fail("Creation canceled.");

      prog("Creating Pippin console bundle", 0, 0);
      auto cfg = Model::freshConfig(cleanName, QStringLiteral("pippin"));
      cfg["ramMB"] = chosenRam;
      cfg["pippinVideoOut"] = chosenVideo;
      cfg["width"] = 640;
      cfg["height"] = (chosenVideo == "pal") ? 512 : 480;
      if (!chosenRom.isEmpty())
        cfg["pippinROMPath"] = chosenRom;
      cfg["pippinControls"] = chosenControls.toJson();
      if (!finalCdPath.isEmpty()) {
        cfg["cdImagePath"] = finalCdPath;
        cfg["bootFromCD"] = true;
      } else {
        cfg["bootFromCD"] = false;
      }
      cfg = Model::validate(cfg);

      const QString folder = Model::uniqueFolder(chosenSaveDir, cleanName);
      bool ok = false;
      auto cleanup = qScopeGuard([&] {
        if (!ok)
          QDir(folder).removeRecursively();
      });

      QFile flash(folder + "/flash.img");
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

      Model::writeJSON(folder + "/config.json", cfg);
      ok = true;
      return Model::readMachine(folder);
    }));
  };

  connect(&createWatcher, &QFutureWatcher<Model::Machine>::finished, &d, [&] {
    creating = false;
    progTitle->hide();
    progBar->hide();
    progDetail->hide();
    progHint->hide();
    try {
      const auto m = createWatcher.result();
      registerMachine(m);
      createdMachineId = m.id();
      ready = true;
      const QString discName =
          m.config["cdImagePath"].toString().isEmpty()
              ? QStringLiteral("None (Insert CD splash screen)")
              : QFileInfo(m.config["cdImagePath"].toString()).fileName();
      readySummary->setText(
          QString("Console: %1\nHardware: PowerPC 603 · %2 MB RAM · %3 · 128 KB Save Flash\n"
                  "Boot ROM: %4\nDisc: %5")
              .arg(m.name())
              .arg(m.config["ramMB"].toInt())
              .arg(m.config["pippinVideoOut"].toString().toUpper())
              .arg(romLabel, discName));
      readyGroup->show();
      readyNote->show();
      setError({});
    } catch (const std::exception &e) {
      setError(QString::fromUtf8(e.what()));
    }
    updateButtons();
  });

  connect(nextBtn, &PButton::clicked, &d, [&] {
    setError({});
    const int idx = stack->currentIndex();
    if (idx == 3) {
      beginCreation();
      return;
    }
    const int next = idx + 1;
    stack->setCurrentIndex(next);
    if (next == 2 && !catalogLoaded)
      loadCatalog(false);
    updateButtons();
  });

  connect(backBtn, &PButton::clicked, &d, [&] {
    setError({});
    const int idx = stack->currentIndex();
    if (idx == 4 && !creating && !ready)
      stack->setCurrentIndex(3);
    else if (idx > 0)
      stack->setCurrentIndex(idx - 1);
    updateButtons();
  });

  connect(cancelBtn, &PButton::clicked, &d, [&] {
    if (creating) {
      createCancel = true;
      cancelBtn->setEnabled(false);
      progTitle->setText("Canceling…");
    } else {
      romCancel = true;
      d.done();
    }
  });

  connect(startBtn, &PButton::clicked, &d, [&] {
    for (int i = 0; i < machines.size(); ++i) {
      if (machines[i].id() == createdMachineId) {
        select(i);
        d.done();
        try {
          startSelected();
        } catch (const std::exception &e) {
          problem(this, e.what());
        }
        return;
      }
    }
    d.done();
  });

  d.canClose = [&] {
    if (creating || downloadingRom) {
      romCancel = true;
      createCancel = true;
      return false;
    }
    return true;
  };

  updateButtons();
  d.exec();
  if (romWatcher.isRunning()) {
    romCancel = true;
    romWatcher.waitForFinished();
  }
  if (createWatcher.isRunning()) {
    createCancel = true;
    createWatcher.waitForFinished();
  }
  if (catalogWatcher.isRunning())
    catalogWatcher.waitForFinished();
}
