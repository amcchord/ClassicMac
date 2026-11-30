#include "app.h"
#include "cli.h"
#include "printer.h"
#include "qualification.h"
#include <QMessageBox>
#include <QSessionManager>
#include <QSocketNotifier>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#ifdef Q_OS_WIN
#include <windows.h>
#else
#include <csignal>
#include <fcntl.h>
#include <unistd.h>
#endif

namespace {
#ifdef Q_OS_WIN
App *gCtrlApp = nullptr;
BOOL WINAPI consoleCtrlHandler(DWORD ctrlType) {
  if (ctrlType == CTRL_C_EVENT || ctrlType == CTRL_BREAK_EVENT ||
      ctrlType == CTRL_CLOSE_EVENT) {
    if (gCtrlApp) {
      QMetaObject::invokeMethod(
          gCtrlApp, [] {
            if (gCtrlApp)
              gCtrlApp->requestDirectLaunchStop(false);
          },
          Qt::QueuedConnection);
    }
    return TRUE;
  }
  return FALSE;
}
#else
int gSignalFd[2] = {-1, -1};
void handlePosixSignal(int) {
  const char b = 1;
  if (gSignalFd[1] >= 0) {
    const auto ignored = ::write(gSignalFd[1], &b, 1);
    Q_UNUSED(ignored);
  }
}
#endif
} // namespace

int main(int argc, char **argv) {
  if (argc >= 4 && std::strcmp(argv[1], "--tcp-bridge") == 0)
    return Printer::runTcpBridge(QString::fromUtf8(argv[2]),
                                 static_cast<quint16>(std::atoi(argv[3])));
  // The Platinum artwork is pixel art: fractional UI zoom makes alternate
  // stripes, glyph strokes and bevels different widths. Keep OS DPI awareness
  // while snapping the interface to the nearest whole physical-pixel zoom.
  QGuiApplication::setHighDpiScaleFactorRoundingPolicy(
      Qt::HighDpiScaleFactorRoundingPolicy::Round);
  QApplication app(argc, argv);
  app.setApplicationName("ClassicMac");
  app.setApplicationVersion(CLASSICMAC_VERSION);
  app.setOrganizationName("ClassicMac");
  QGuiApplication::setDesktopFileName("classicmac");
  app.setQuitOnLastWindowClosed(false);
  installPlatinumStyle();
  auto args = app.arguments();
  try {
    if (args.contains("--qualification-engine"))
      return qualificationEngine();
    if (args.contains("--display-test")) {
      int i = args.indexOf("--display-test");
      displayTests(args.value(i + 1), args.value(i + 2));
      return 0;
    }
    if (args.contains("--catalog-check")) {
      auto rows = Library::load();
      QSet<QString> ids;
      for (auto row : rows)
        ids.insert(row.toObject()["id"].toString());
      for (auto id :
           {"system-7.5.5-base-v1", "mac-os-8.1-base-v1", "mac-os-8.6-base-v1",
            "mac-os-7.5.5-v1", "os921-full-v4", "mac-os-x-10-4-11-tiger-period-v1"})
        if (!ids.contains(id))
          Model::fail("Missing ClassicMac or RetroBoot Library image.");
      std::printf("Native HTTPS catalog check passed: %lld editions, including "
                  "ClassicMac and RetroBoot images.\n",
                  static_cast<long long>(rows.size()));
      return 0;
    }
    if (args.contains("--qualify-osx")) {
      qualifyOSX(args.value(args.indexOf("--qualify-osx") + 1));
      return 0;
    }
    if (args.contains("--self-test")) {
      int i = args.indexOf("--self-test");
      return selfTest(args.value(i + 1), args.value(i + 2));
    }
    const bool qualifyMode = args.contains("--qualify");
    CLI::ParseResult cli;
    if (!qualifyMode) {
      cli = CLI::parse(args);
      if (cli.action == CLI::Action::Help) {
        CLI::attachParentConsole();
        std::printf("%s", CLI::usageText().toUtf8().constData());
        return 0;
      }
      if (cli.action == CLI::Action::Version) {
        CLI::attachParentConsole();
        std::printf("ClassicMac %s\n", CLASSICMAC_VERSION);
        return 0;
      }
      if (cli.action == CLI::Action::ListMachines) {
        CLI::attachParentConsole();
        const auto list = CLI::loadLibraryMachines();
        std::printf("%s", CLI::formatMachineList(list).toUtf8().constData());
        return 0;
      }
      if (cli.action == CLI::Action::Error) {
        CLI::attachParentConsole();
        std::fprintf(stderr,
                     "ClassicMac: %s\nRun 'classicmac --help' for usage.\n",
                     cli.error.toUtf8().constData());
        return 2;
      }
    }

    const bool directLaunch = !qualifyMode && cli.action == CLI::Action::Launch;
    App window(directLaunch);
    if (!directLaunch)
      window.show();

#ifndef QT_NO_SESSIONMANAGER
    QObject::connect(&app, &QGuiApplication::commitDataRequest, &window,
                     [&window](QSessionManager &sm) {
                       if (window.engines.isEmpty())
                         return;
                       sm.setRestartHint(QSessionManager::RestartNever);
                       if (sm.allowsInteraction()) {
                         if (!window.requestQuit())
                           sm.cancel();
                         sm.release();
                         return;
                       }
                       for (auto *e : window.engines.values())
                         if (e && e->running && !e->stoppingRequested() &&
                             !Model::isOSXFamily(e->machine.family())) {
                           try {
                             e->shutdown();
                           } catch (...) {
                           }
                         }
                       QElapsedTimer wait;
                       wait.start();
                       while (!window.engines.isEmpty() && wait.elapsed() < 5000)
                         QCoreApplication::processEvents(QEventLoop::AllEvents,
                                                         50);
                     });
#endif
    if (directLaunch) {
#ifdef Q_OS_WIN
      gCtrlApp = &window;
      SetConsoleCtrlHandler(consoleCtrlHandler, TRUE);
#else
      if (::pipe(gSignalFd) == 0) {
        ::fcntl(gSignalFd[0], F_SETFL, O_NONBLOCK);
        ::fcntl(gSignalFd[1], F_SETFL, O_NONBLOCK);
        auto *sn = new QSocketNotifier(gSignalFd[0], QSocketNotifier::Read, &window);
        QObject::connect(sn, &QSocketNotifier::activated, &window,
                         [&window, sn] {
                           sn->setEnabled(false);
                           char buf[64];
                           while (::read(gSignalFd[0], buf, sizeof(buf)) > 0) {
                           }
                           window.requestDirectLaunchStop(false);
                           sn->setEnabled(true);
                         });
        struct sigaction sa{};
        sa.sa_handler = handlePosixSignal;
        sigemptyset(&sa.sa_mask);
        sa.sa_flags = SA_RESTART;
        ::sigaction(SIGINT, &sa, nullptr);
        ::sigaction(SIGTERM, &sa, nullptr);
      }
#endif
      const CLI::LaunchOptions launchOpts = cli.options;
      QTimer::singleShot(0, &window, [&window, launchOpts] {
        window.startDirectLaunch(launchOpts);
      });
    } else if (!qualifyMode && !cli.openBundlePath.isEmpty()) {
      const QFileInfo info(cli.openBundlePath);
      if (info.isDir()) {
        try {
          window.addMachine(cli.openBundlePath);
        } catch (const std::exception &e) {
          problem(&window, QString::fromUtf8(e.what()));
        }
      }
    }
    if (qualifyMode) {
      if (qEnvironmentVariableIsEmpty("CLASSICMAC_TEST_HOME") ||
          qEnvironmentVariableIsEmpty("CLASSICMAC_TEST_DOCUMENTS") ||
          qEnvironmentVariableIsEmpty("CLASSICMAC_QUALIFY"))
        Model::fail("Qualification requires isolated test data and documents "
                    "directories.");
      QApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
      int i = args.indexOf("--qualify");
      QTimer::singleShot(100, &window, [&window, args, i] {
        qualify(&window, args.value(i + 1));
      });
    }
    const int rc = app.exec();
#ifdef Q_OS_WIN
    gCtrlApp = nullptr;
#else
    if (gSignalFd[0] >= 0) {
      ::close(gSignalFd[0]);
      gSignalFd[0] = -1;
    }
    if (gSignalFd[1] >= 0) {
      ::close(gSignalFd[1]);
      gSignalFd[1] = -1;
    }
#endif
    return rc;
  } catch (const std::exception &e) {
    std::fprintf(stderr, "ClassicMac: %s\n", e.what());
#ifdef Q_OS_WIN
    const bool headless = args.contains("--self-test") ||
                          args.contains("--catalog-check") ||
                          args.contains("--display-test") ||
                          args.contains("--qualification-engine") ||
                          args.contains("--qualify") ||
                          args.contains("--qualify-osx");
    if (!headless)
      QMessageBox::critical(nullptr, "ClassicMac", QString::fromUtf8(e.what()));
#endif
    return 1;
  }
}
