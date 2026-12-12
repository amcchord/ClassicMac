#pragma once
#include "machine.h"
#include "vnc.h"
namespace Printer {
class Server;
}
namespace WebProxy {
class Server;
}
struct MediaDriveStatus {
  QString device;
  QString path;
  bool inserted = false;
  bool removable = false;
  bool locked = false;
  bool trayOpen = false;
};
class Engine : public QObject {
  Q_OBJECT
public:
  Model::Machine machine;
  std::function<void(QJsonObject &)> configOverlay;
  bool ephemeralOverrides = false;
  VNC vnc;
  bool running = false, paused = false, muted = false, audioUnavailable = false,
       silentAudioFallback = false;
  QString usbTransferDiskPath;
  QString log;
  int port = 0;
  explicit Engine(Model::Machine, QObject *parent = nullptr);
  ~Engine() override;
  qint64 processId() const { return process.processId(); }
  bool stoppingRequested() const { return stopping; }
  bool forcedStopRequested() const { return forced; }
  bool osxShutdownInProgress() const { return osxShuttingDown; }
  QImage currentFrame() const;
  static bool detectOsxMenuOpened(int width, int height,
                                  const QByteArray &beforeRgb,
                                  const QByteArray &currentRgb);
  static bool detectOsxMenuSelectionMoved(int width, int height,
                                          const QByteArray &prevMenuRgb,
                                          const QByteArray &currentRgb);
  static bool detectOsxConfirmationDialog(int width, int height,
                                          const QByteArray &beforeRgb,
                                          const QByteArray &currentRgb);
  static bool hasBlessedSystemFolder(const QString &diskPath);
  static void applyQuadraBootPRAM(const QString &pramPath,
                                  const QJsonObject &config);
  void start();
  QJsonValue command(QString name, QJsonObject args = {});
  QJsonValue hmp(const QString &);
  QMap<QString, MediaDriveStatus> queryMedia();
  void ejectMedia(const QString &device, bool force = false,
                  bool *needsForceOut = nullptr);
  void insertMedia(const QString &device, const QString &path, bool force = false,
                   bool *needsForceOut = nullptr);
  void pause();
  void resume();
  void setMuted(bool mute);
  void toggleMute();
  bool supportsUsbTransferDisk() const;
  static QPair<QString, QString> usbTransferBusAndPort(const Model::Machine &m);
  void attachUsbTransferDisk(const QString &path);
  void detachUsbTransferDisk();
  void setPippinButtons(quint32 mask);
  void shutdown(bool restart = false);
  void forceQuit();
  void forceRestart();
  void forceOff();
  static QList<QStringList> pastePlan(QString text);
  void paste(QString text, bool slow, std::atomic_bool &cancel,
             const std::function<void(int, int)> &progress);
signals:
  void changed();
  void mediaChanged();
  void exited(bool restart, QString error);
  void response(int id, QJsonObject message);
  void greeting();

private:
  friend class Qualification;
  QProcess process;
  QByteArray buffer;
  bool initializing = false, stopping = false, restarting = false,
       forced = false, osxShuttingDown = false;
  int sequence = 0;
  quint32 lastPippinButtons = 0;
  QString reason;
  QByteArray password;
  QTimer bootHandoffTimer;
  Printer::Server *printServer = nullptr;
  WebProxy::Server *webProxy = nullptr;
  QFile sessionLogFile;
  qint64 sessionLogBytes = 0;
  bool sessionLogCapped = false;
  void stopPrintServer();
  void stopWebProxy();
  void openSessionLog(const QString &executable);
  void appendSessionLog(const QByteArray &chunk);
  void closeSessionLog();
  void read();
};
