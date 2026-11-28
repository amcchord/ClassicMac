#pragma once

#include "catalog.h"
#include "widgets.h"
#include <QJsonObject>
#include <QMap>
#include <QSet>
#include <QStringList>
#include <QtCore>
#include <atomic>
#include <functional>

namespace Pippin {

enum class Button {
  DpadUp,
  DpadDown,
  DpadLeft,
  DpadRight,
  Blue,
  Yellow,
  Green,
  Red,
  Square,
  Circle,
  Triangle,
  LeftTrigger,
  RightTrigger,
};

enum class GamepadInput {
  DpadUp,
  DpadDown,
  DpadLeft,
  DpadRight,
  ButtonY,
  ButtonX,
  ButtonB,
  ButtonA,
  LeftShoulder,
  RightShoulder,
  LeftTrigger,
  RightTrigger,
  LeftThumbstickButton,
  RightThumbstickButton,
  ButtonOptions,
  ButtonMenu,
  ButtonHome,
};

enum class StickMode {
  BothTrackball,
  LeftTrackball,
  RightTrackball,
  LeftDpadRightTrackball,
  Disabled,
};

struct ButtonInfo {
  Button button;
  const char *key;
  const char *label;
  quint32 bitMask;
  QRgb accentRgb; // 0 when neutral
};

const QList<ButtonInfo> &allButtons();
quint32 buttonBitMask(Button b);
QString buttonJsonKey(Button b);
QString buttonLabel(Button b);
QRgb buttonAccent(Button b);

QList<QPair<GamepadInput, QString>> allGamepadInputs();
QString gamepadInputJsonKey(GamepadInput g);
bool parseGamepadInputJsonKey(const QString &key, GamepadInput &out);

QList<QPair<StickMode, QString>> allStickModes();
QString stickModeJsonKey(StickMode m);
StickMode parseStickModeJsonKey(const QString &key);

/// Converts between Qt::Key values and macOS Carbon HIToolbox kVK_* codes
/// stored in config.json (`pippinControls.keyboardBindings`). Returns 0xFFFF if unmapped.
quint16 qtKeyToCarbon(int qtKey);
int carbonToQtKey(quint16 carbon);
QString carbonKeyLabel(quint16 carbon);

struct Controls {
  bool keyboardMappingEnabled = true;
  QMap<QString, quint16> keyboardBindings;
  bool gamepadEnabled = true;
  QMap<QString, GamepadInput> gamepadBindings;
  StickMode stickMode = StickMode::BothTrackball;
  double stickSensitivity = 1.0;
  double stickDeadzone = 0.15;

  static Controls defaultConfig();
  static Controls fromJson(const QJsonObject &obj);
  QJsonObject toJson() const;

  static double clampedSensitivity(double v);
  static double clampedDeadzone(double v);

  bool hasKeyForButton(Button b) const;
  quint16 keyForButton(Button b) const;
  void setKeyForButton(Button b, quint16 carbonKey);
  void clearKeyForButton(Button b);
  bool buttonForQtKey(int qtKey, Button &outButton) const;

  bool hasGamepadForButton(Button b) const;
  GamepadInput gamepadForButton(Button b) const;
  void setGamepadForButton(Button b, GamepadInput input);
  void clearGamepadForButton(Button b);
};

/// Translates normalized analog stick axes (x right +, y up +) into
/// screen-space trackball deltas (dx right +, dy down +) matching macOS.
void stickTrackballDelta(double x, double y, double deadzone, double sensitivity,
                         double &outDx, double &outDy);

/// Aggregates physical game controller polling across Windows XInput and Linux /dev/input/js*.
class GamepadPoller {
public:
  struct PollResult {
    quint32 buttonMask = 0;
    double trackballDx = 0.0;
    double trackballDy = 0.0;
    QSet<GamepadInput> pressedInputs;
  };

  GamepadPoller();
  ~GamepadPoller();

  QStringList connectedNames();
  PollResult poll(const Controls &controls);

private:
  struct Impl;
  Impl *impl = nullptr;
};

struct GameEntry {
  QString id;
  QString title;
  QString displayName;
  QString region; // "USA", "Japan", "Europe", "Other"
  QString sourceLabel; // "Redump" or "Archive.org"
  QString collection;
  QString fileName;
  QString downloadUrl;
  qint64 archiveBytes = 0;
  QString sha1;
  QString suggestedVideoOut; // "ntsc" or "pal"
  int featuredRank = 999999;

  QString safeBaseFileName() const;
  QString localIsoPath() const;
  bool isInstalledLocally() const;
  bool matches(const QString &query, const QString &regionFilter) const;
};

QString mediaDirectory();
QString pippinDownloadsCacheDirectory();

QList<GameEntry> parseArchiveFiles(const QByteArray &jsonData,
                                   const QString &collection,
                                   const QString &sourceLabel);
QList<GameEntry> mergeAndSortGames(const QList<QList<GameEntry>> &lists);
QList<GameEntry> fetchGameCatalog(std::atomic_bool &cancel);

QString downloadAndExtractGame(const GameEntry &entry, std::atomic_bool &cancel,
                               const Library::Progress &progress,
                               const QString &customCacheDir = {},
                               const QString &customDestIso = {});

QString convertLocalDisc(const QString &sourcePath, const QString &destIsoPath,
                         std::atomic_bool &cancel,
                         const Library::Progress &progress);

/// Reusable Platinum widget for editing Pippin keyboard & game controller mappings.
class ControlsWidget : public QWidget {
  Q_OBJECT
public:
  explicit ControlsWidget(const Controls &initial, QWidget *parent = nullptr);
  ~ControlsWidget() override;

  Controls controls() const { return current; }
  void setControls(const Controls &next);

signals:
  void controlsChanged(const Pippin::Controls &next);

protected:
  bool eventFilter(QObject *obj, QEvent *event) override;

private:
  struct RowWidgets {
    Button button;
    PButton *keyBtn = nullptr;
    PButton *clearKeyBtn = nullptr;
    PCombo *padCombo = nullptr;
    PButton *setPadBtn = nullptr;
  };

  Controls current;
  GamepadPoller poller;
  QTimer pollTimer;
  bool capturingKey = false;
  Button capturingKeyButton = Button::Blue;
  bool capturingPad = false;
  Button capturingPadButton = Button::Blue;
  QSet<GamepadInput> padCaptureBaseline;

  PButton *kbdEnableCheck = nullptr;
  PButton *padEnableCheck = nullptr;
  PLabel *controllerLabel = nullptr;
  PCombo *stickModeCombo = nullptr;
  PCombo *speedCombo = nullptr;
  QList<RowWidgets> rows;

  void rebuildUiFromControls();
  void refreshControllerStatus();
  void stopAllCaptures();
  void beginKeyCapture(Button b);
  void beginPadCapture(Button b);
  void pollGamepad();
};

} // namespace Pippin
