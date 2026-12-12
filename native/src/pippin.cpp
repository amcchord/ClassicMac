#include "pippin.h"
#include "CMachineArchive.h"
#include "transfer_meter.h"
#include <QDir>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QGridLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QKeyEvent>
#include <QRegularExpression>
#include <QSaveFile>
#include <QScrollArea>
#include <QStandardPaths>
#include <QUuid>
#include <QtNetwork>
#include <algorithm>
#include <cmath>
#include <cstring>

#ifdef Q_OS_WIN
#include <windows.h>
#elif defined(Q_OS_LINUX)
#include <errno.h>
#include <fcntl.h>
#include <linux/joystick.h>
#include <sys/ioctl.h>
#include <unistd.h>
#endif

using Model::fail;
using namespace Platinum;

namespace Pippin {

namespace {

constexpr qint64 kMinDiscBytes = 1048576;
constexpr qint64 kMaxDiscBytes = 1200000000LL;
constexpr qint64 kMaxCatalogBytes = 8 * 1048576;

struct KeyPair {
  int qtKey;
  quint16 carbon;
  const char *label;
};

// Matches Carbon HIToolbox kVK_* constants stored in VMConfig JSON on macOS.
constexpr KeyPair kKeyTable[] = {
    {Qt::Key_A, 0x00, "A"},
    {Qt::Key_S, 0x01, "S"},
    {Qt::Key_D, 0x02, "D"},
    {Qt::Key_F, 0x03, "F"},
    {Qt::Key_H, 0x04, "H"},
    {Qt::Key_G, 0x05, "G"},
    {Qt::Key_Z, 0x06, "Z"},
    {Qt::Key_X, 0x07, "X"},
    {Qt::Key_C, 0x08, "C"},
    {Qt::Key_V, 0x09, "V"},
    {Qt::Key_B, 0x0B, "B"},
    {Qt::Key_Q, 0x0C, "Q"},
    {Qt::Key_W, 0x0D, "W"},
    {Qt::Key_E, 0x0E, "E"},
    {Qt::Key_R, 0x0F, "R"},
    {Qt::Key_Y, 0x10, "Y"},
    {Qt::Key_T, 0x11, "T"},
    {Qt::Key_1, 0x12, "1"},
    {Qt::Key_2, 0x13, "2"},
    {Qt::Key_3, 0x14, "3"},
    {Qt::Key_4, 0x15, "4"},
    {Qt::Key_6, 0x16, "6"},
    {Qt::Key_5, 0x17, "5"},
    {Qt::Key_Equal, 0x18, "="},
    {Qt::Key_9, 0x19, "9"},
    {Qt::Key_7, 0x1A, "7"},
    {Qt::Key_Minus, 0x1B, "-"},
    {Qt::Key_8, 0x1C, "8"},
    {Qt::Key_0, 0x1D, "0"},
    {Qt::Key_BracketRight, 0x1E, "]"},
    {Qt::Key_O, 0x1F, "O"},
    {Qt::Key_U, 0x20, "U"},
    {Qt::Key_BracketLeft, 0x21, "["},
    {Qt::Key_I, 0x22, "I"},
    {Qt::Key_P, 0x23, "P"},
    {Qt::Key_Return, 0x24, "Return"},
    {Qt::Key_L, 0x25, "L"},
    {Qt::Key_J, 0x26, "J"},
    {Qt::Key_Apostrophe, 0x27, "'"},
    {Qt::Key_K, 0x28, "K"},
    {Qt::Key_Semicolon, 0x29, ";"},
    {Qt::Key_Backslash, 0x2A, "\\"},
    {Qt::Key_Comma, 0x2B, ","},
    {Qt::Key_Slash, 0x2C, "/"},
    {Qt::Key_N, 0x2D, "N"},
    {Qt::Key_M, 0x2E, "M"},
    {Qt::Key_Period, 0x2F, "."},
    {Qt::Key_Tab, 0x30, "Tab"},
    {Qt::Key_Space, 0x31, "Space"},
    {Qt::Key_QuoteLeft, 0x32, "`"},
    {Qt::Key_Backspace, 0x33, "Delete"},
    {Qt::Key_Escape, 0x35, "Esc"},
    {Qt::Key_Enter, 0x4C, "Num Enter"},
    {Qt::Key_F5, 0x60, "F5"},
    {Qt::Key_F6, 0x61, "F6"},
    {Qt::Key_F7, 0x62, "F7"},
    {Qt::Key_F3, 0x63, "F3"},
    {Qt::Key_F8, 0x64, "F8"},
    {Qt::Key_F9, 0x65, "F9"},
    {Qt::Key_F11, 0x67, "F11"},
    {Qt::Key_F10, 0x6D, "F10"},
    {Qt::Key_F12, 0x6F, "F12"},
    {Qt::Key_Home, 0x73, "Home"},
    {Qt::Key_PageUp, 0x74, "Page Up"},
    {Qt::Key_Delete, 0x75, "Fwd Del"},
    {Qt::Key_F4, 0x76, "F4"},
    {Qt::Key_End, 0x77, "End"},
    {Qt::Key_F2, 0x78, "F2"},
    {Qt::Key_PageDown, 0x79, "Page Dn"},
    {Qt::Key_F1, 0x7A, "F1"},
    {Qt::Key_Left, 0x7B, "Left ←"},
    {Qt::Key_Right, 0x7C, "Right →"},
    {Qt::Key_Down, 0x7D, "Down ↓"},
    {Qt::Key_Up, 0x7E, "Up ↑"},
};

struct GamepadMapEntry {
  GamepadInput input;
  const char *key;
  const char *label;
};

constexpr GamepadMapEntry kGamepadTable[] = {
    {GamepadInput::DpadUp, "dpadUp", "D-Pad Up"},
    {GamepadInput::DpadDown, "dpadDown", "D-Pad Down"},
    {GamepadInput::DpadLeft, "dpadLeft", "D-Pad Left"},
    {GamepadInput::DpadRight, "dpadRight", "D-Pad Right"},
    {GamepadInput::ButtonY, "buttonY", "Y / Triangle"},
    {GamepadInput::ButtonX, "buttonX", "X / Square"},
    {GamepadInput::ButtonB, "buttonB", "B / Circle"},
    {GamepadInput::ButtonA, "buttonA", "A / Cross"},
    {GamepadInput::LeftShoulder, "leftShoulder", "LB / L1"},
    {GamepadInput::RightShoulder, "rightShoulder", "RB / R1"},
    {GamepadInput::LeftTrigger, "leftTrigger", "LT / L2"},
    {GamepadInput::RightTrigger, "rightTrigger", "RT / R2"},
    {GamepadInput::LeftThumbstickButton, "leftThumbstickButton", "L3 (Left Stick)"},
    {GamepadInput::RightThumbstickButton, "rightThumbstickButton", "R3 (Right Stick)"},
    {GamepadInput::ButtonOptions, "buttonOptions", "View / Options"},
    {GamepadInput::ButtonMenu, "buttonMenu", "Menu / Start"},
    {GamepadInput::ButtonHome, "buttonHome", "Home / Guide"},
};

struct StickModeEntry {
  StickMode mode;
  const char *key;
  const char *label;
};

constexpr StickModeEntry kStickModeTable[] = {
    {StickMode::BothTrackball, "bothTrackball", "Both Sticks → Trackball"},
    {StickMode::LeftTrackball, "leftTrackball", "Left Stick → Trackball"},
    {StickMode::RightTrackball, "rightTrackball", "Right Stick → Trackball"},
    {StickMode::LeftDpadRightTrackball, "leftDpadRightTrackball", "Left Stick → D-Pad, Right → Trackball"},
    {StickMode::Disabled, "disabled", "Sticks Disabled"},
};

bool isSecureHttpsUrl(const QUrl &u) {
  return u.isValid() && u.scheme() == QLatin1String("https") &&
         u.userInfo().isEmpty() && !u.hasFragment() && !u.host().isEmpty();
}

QUrl requireSecureHttps(const QString &raw) {
  QUrl u(raw);
  if (!isSecureHttpsUrl(u))
    fail("Pippin downloads require HTTPS.");
  return u;
}

bool isAllowedArchiveHost(const QUrl &candidate, const QUrl &initial) {
  if (candidate.host() == initial.host() && candidate.port(443) == initial.port(443))
    return true;
  if (candidate.port(443) == 443 &&
      (candidate.host() == QLatin1String("archive.org") ||
       candidate.host().endsWith(QLatin1String(".archive.org"))))
    return true;
  return false;
}

void httpRequest(const QUrl &initial, const QByteArray &range, qint64 maxBytes,
                 std::atomic_bool &cancel,
                 const std::function<void(QNetworkReply *)> &onHeaders,
                 const std::function<void(QByteArray)> &onChunk,
                 int totalTimeoutMs) {
  QNetworkAccessManager manager;
  QUrl u = initial;
  QElapsedTimer totalTimer;
  if (totalTimeoutMs > 0)
    totalTimer.start();

  for (int redirect = 0; redirect < 5; ++redirect) {
    if (cancel)
      fail("Download canceled.");
    if (totalTimeoutMs > 0 && totalTimer.elapsed() >= totalTimeoutMs)
      fail("The request timed out.");

    QNetworkRequest req(u);
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                     QNetworkRequest::ManualRedirectPolicy);
    req.setTransferTimeout(
        totalTimeoutMs > 0
            ? int(std::max<qint64>(1, totalTimeoutMs - totalTimer.elapsed()))
            : 30000);
    req.setRawHeader("Accept-Encoding", "identity");
    req.setRawHeader("User-Agent", "ClassicMac/" CLASSICMAC_VERSION " Native");
    if (!range.isEmpty())
      req.setRawHeader("Range", range);

    auto *reply = manager.get(req);
    QEventLoop loop;
    QTimer poll;
    poll.setInterval(80);
    QString failure;
    bool checked = false;
    bool redirecting = false;
    qint64 received = 0;

    auto consume = [&] {
      if (!failure.isEmpty())
        return;
      try {
        if (cancel)
          fail("Download canceled.");
        if (totalTimeoutMs > 0 && totalTimer.elapsed() >= totalTimeoutMs)
          fail("The request timed out.");
        if (!checked) {
          if (!reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).isValid())
            return;
          const int status =
              reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
          redirecting = status == 301 || status == 302 || status == 303 ||
                        status == 307 || status == 308;
          if (!redirecting && onHeaders)
            onHeaders(reply);
          checked = true;
        }
        if (redirecting) {
          reply->readAll();
          return;
        }
        const QByteArray bytes = reply->readAll();
        received += bytes.size();
        if (maxBytes > 0 && received > maxBytes)
          fail("Response exceeded expected size.");
        if (!bytes.isEmpty() && onChunk)
          onChunk(bytes);
      } catch (const std::exception &e) {
        failure = QString::fromUtf8(e.what());
        reply->abort();
      }
    };

    QObject::connect(reply, &QNetworkReply::readyRead, &loop, consume);
    QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
    QObject::connect(&poll, &QTimer::timeout, &loop, [&] {
      if (cancel) {
        failure = QStringLiteral("Download canceled.");
        reply->abort();
      } else if (totalTimeoutMs > 0 && totalTimer.elapsed() >= totalTimeoutMs) {
        failure = QStringLiteral("The request timed out.");
        reply->abort();
      }
    });
    poll.start();
    loop.exec();
    poll.stop();
    if (failure.isEmpty())
      consume();

    const int status =
        reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const QUrl next =
        reply->attribute(QNetworkRequest::RedirectionTargetAttribute).toUrl();
    const auto netErr = reply->error();
    const QString netMsg = reply->errorString();
    delete reply;

    if (!failure.isEmpty())
      fail(failure);
    if (redirecting) {
      const QUrl target = u.resolved(next);
      if (!isSecureHttpsUrl(target) || !isAllowedArchiveHost(target, initial))
        fail("Download redirected to an untrusted host or non-HTTPS URL.");
      u = target;
      continue;
    }
    if (netErr != QNetworkReply::NoError || status < 200 || status >= 300)
      fail("The download could not complete: " + netMsg);
    return;
  }
  fail("Too many download redirects.");
}

QString cleanTitleFromFile(const QString &fileName) {
  QString base = fileName.endsWith(".zip", Qt::CaseInsensitive)
                     ? fileName.left(fileName.size() - 4)
                     : QFileInfo(fileName).completeBaseName();
  QString out;
  int depth = 0;
  for (QChar ch : base) {
    if (ch == '(')
      ++depth;
    else if (ch == ')')
      depth = std::max(0, depth - 1);
    else if (depth == 0)
      out.append(ch);
  }
  out.replace(QRegularExpression("\\s{2,}"), " ");
  return out.trimmed();
}

QString detectRegion(const QString &name) {
  const QString low = name.toLower();
  if (low.contains("(usa)") || low.contains("(us)") || low.contains(", usa)") ||
      low.contains("(usa,"))
    return QStringLiteral("USA");
  if (low.contains("(japan)") || low.contains("(jp)") || low.contains("(ja)"))
    return QStringLiteral("Japan");
  if (low.contains("(europe)") || low.contains("(eu)") || low.contains("(uk)") ||
      low.contains("(france)") || low.contains("(germany)"))
    return QStringLiteral("Europe");
  if (low.contains("(world)") || low.contains("(en"))
    return QStringLiteral("USA");
  return QStringLiteral("Other");
}

int computeFeaturedRank(const QString &title) {
  static const QStringList kFeatured = {
      QStringLiteral("super marathon"),
      QStringLiteral("pippin navigator"),
      QStringLiteral("@world basics"),
      QStringLiteral("macintosh on pippin"),
      QStringLiteral("mr. potato head"),
      QStringLiteral("power rangers"),
      QStringLiteral("saban's power rangers"),
      QStringLiteral("tamagotchi"),
      QStringLiteral("tunin' glue"),
      QStringLiteral("tv works"),
  };
  const QString low = title.toLower();
  for (int i = 0; i < kFeatured.size(); ++i) {
    if (low.contains(kFeatured[i]))
      return i;
  }
  return 999999;
}

QString buildArchiveDownloadUrl(const QString &collection, const QString &fileName) {
  QUrl url;
  url.setScheme(QStringLiteral("https"));
  url.setHost(QStringLiteral("archive.org"));
  const QByteArray cEnc = QUrl::toPercentEncoding(collection);
  const QByteArray fEnc = QUrl::toPercentEncoding(fileName);
  url.setPath(QStringLiteral("/download/") + QString::fromLatin1(cEnc) +
                  QStringLiteral("/") + QString::fromLatin1(fEnc),
              QUrl::TolerantMode);
  return url.toString(QUrl::FullyEncoded);
}

struct BridgeCtx {
  std::atomic_bool *cancel = nullptr;
  Library::Progress progress;
  QString phase;
};

void cProgressTrampoline(void *raw, int64_t done, int64_t total) {
  auto *b = static_cast<BridgeCtx *>(raw);
  if (b && b->progress)
    b->progress(b->phase, qint64(done), qint64(total));
}

bool cCancelTrampoline(void *raw) {
  auto *b = static_cast<BridgeCtx *>(raw);
  return b && b->cancel && b->cancel->load();
}

} // namespace

const QList<ButtonInfo> &allButtons() {
  static const QList<ButtonInfo> list = {
      {Button::DpadUp, "dpadUp", "D-Pad Up", 1u << 10, 0},
      {Button::DpadDown, "dpadDown", "D-Pad Down", 1u << 13, 0},
      {Button::DpadLeft, "dpadLeft", "D-Pad Left", 1u << 11, 0},
      {Button::DpadRight, "dpadRight", "D-Pad Right", 1u << 12, 0},
      {Button::Blue, "blue", "Blue (Top)", 1u << 8, 0xff1e6ae5},
      {Button::Yellow, "yellow", "Yellow (Left)", 1u << 9, 0xffe5b800},
      {Button::Green, "green", "Green (Right)", 1u << 15, 0xff169c38},
      {Button::Red, "red", "Red (Bottom)", 1u << 14, 0xffd92626},
      {Button::Square, "square", "Square (Left)", 1u << 0, 0},
      {Button::Circle, "circle", "Circle (Center)", 1u << 1, 0},
      {Button::Triangle, "triangle", "Triangle (Right)", 1u << 2, 0},
      {Button::LeftTrigger, "leftTrigger", "Left Trigger", 1u << 17, 0},
      {Button::RightTrigger, "rightTrigger", "Right Trigger", 1u << 16, 0},
  };
  return list;
}

quint32 buttonBitMask(Button b) {
  for (const auto &info : allButtons())
    if (info.button == b)
      return info.bitMask;
  return 0;
}

QString buttonJsonKey(Button b) {
  for (const auto &info : allButtons())
    if (info.button == b)
      return QString::fromLatin1(info.key);
  return {};
}

QString buttonLabel(Button b) {
  for (const auto &info : allButtons())
    if (info.button == b)
      return QString::fromUtf8(info.label);
  return {};
}

QRgb buttonAccent(Button b) {
  for (const auto &info : allButtons())
    if (info.button == b)
      return info.accentRgb;
  return 0;
}

QList<QPair<GamepadInput, QString>> allGamepadInputs() {
  QList<QPair<GamepadInput, QString>> out;
  for (const auto &entry : kGamepadTable)
    out.append({entry.input, QString::fromUtf8(entry.label)});
  return out;
}

QString gamepadInputJsonKey(GamepadInput g) {
  for (const auto &entry : kGamepadTable)
    if (entry.input == g)
      return QString::fromLatin1(entry.key);
  return {};
}

bool parseGamepadInputJsonKey(const QString &key, GamepadInput &out) {
  for (const auto &entry : kGamepadTable) {
    if (key == QLatin1String(entry.key)) {
      out = entry.input;
      return true;
    }
  }
  return false;
}

QList<QPair<StickMode, QString>> allStickModes() {
  QList<QPair<StickMode, QString>> out;
  for (const auto &entry : kStickModeTable)
    out.append({entry.mode, QString::fromUtf8(entry.label)});
  return out;
}

QString stickModeJsonKey(StickMode m) {
  for (const auto &entry : kStickModeTable)
    if (entry.mode == m)
      return QString::fromLatin1(entry.key);
  return QStringLiteral("bothTrackball");
}

StickMode parseStickModeJsonKey(const QString &key) {
  for (const auto &entry : kStickModeTable) {
    if (key == QLatin1String(entry.key))
      return entry.mode;
  }
  return StickMode::BothTrackball;
}

quint16 qtKeyToCarbon(int qtKey) {
  for (const auto &k : kKeyTable)
    if (k.qtKey == qtKey)
      return k.carbon;
  return 0xFFFFu;
}

int carbonToQtKey(quint16 carbon) {
  for (const auto &k : kKeyTable)
    if (k.carbon == carbon)
      return k.qtKey;
  return 0;
}

QString carbonKeyLabel(quint16 carbon) {
  for (const auto &k : kKeyTable)
    if (k.carbon == carbon)
      return QString::fromUtf8(k.label);
  return QStringLiteral("Key %1").arg(carbon);
}

double Controls::clampedSensitivity(double v) {
  if (!std::isfinite(v))
    return 1.0;
  return std::clamp(v, 0.25, 3.0);
}

double Controls::clampedDeadzone(double v) {
  if (!std::isfinite(v))
    return 0.15;
  return std::clamp(v, 0.05, 0.50);
}

Controls Controls::defaultConfig() {
  Controls c;
  c.keyboardMappingEnabled = true;
  c.keyboardBindings = {
      {"dpadUp", 0x7E},      {"dpadDown", 0x7D},  {"dpadLeft", 0x7B},
      {"dpadRight", 0x7C},   {"blue", 0x0D},      {"yellow", 0x00},
      {"green", 0x02},       {"red", 0x01},       {"square", 0x06},
      {"circle", 0x07},      {"triangle", 0x08},  {"leftTrigger", 0x0C},
      {"rightTrigger", 0x0E},
  };
  c.gamepadEnabled = true;
  c.gamepadBindings = {
      {"dpadUp", GamepadInput::DpadUp},
      {"dpadDown", GamepadInput::DpadDown},
      {"dpadLeft", GamepadInput::DpadLeft},
      {"dpadRight", GamepadInput::DpadRight},
      {"blue", GamepadInput::ButtonY},
      {"yellow", GamepadInput::ButtonX},
      {"green", GamepadInput::ButtonB},
      {"red", GamepadInput::ButtonA},
      {"square", GamepadInput::ButtonOptions},
      {"circle", GamepadInput::LeftShoulder},
      {"triangle", GamepadInput::ButtonMenu},
      {"leftTrigger", GamepadInput::LeftTrigger},
      {"rightTrigger", GamepadInput::RightTrigger},
  };
  c.stickMode = StickMode::BothTrackball;
  c.stickSensitivity = 1.0;
  c.stickDeadzone = 0.15;
  return c;
}

Controls Controls::fromJson(const QJsonObject &obj) {
  if (obj.isEmpty())
    return defaultConfig();
  Controls c = defaultConfig();
  if (obj.contains("keyboardMappingEnabled") &&
      obj["keyboardMappingEnabled"].isBool())
    c.keyboardMappingEnabled = obj["keyboardMappingEnabled"].toBool();
  if (obj.contains("keyboardBindings") && obj["keyboardBindings"].isObject()) {
    c.keyboardBindings.clear();
    const QJsonObject kb = obj["keyboardBindings"].toObject();
    for (auto it = kb.begin(); it != kb.end(); ++it) {
      const double v = it.value().toDouble(-1);
      if (v >= 0 && v <= 65535 && v == quint16(v))
        c.keyboardBindings.insert(it.key(), quint16(v));
    }
  }
  if (obj.contains("gamepadEnabled") && obj["gamepadEnabled"].isBool())
    c.gamepadEnabled = obj["gamepadEnabled"].toBool();
  if (obj.contains("gamepadBindings") && obj["gamepadBindings"].isObject()) {
    c.gamepadBindings.clear();
    const QJsonObject gb = obj["gamepadBindings"].toObject();
    for (auto it = gb.begin(); it != gb.end(); ++it) {
      GamepadInput inp{};
      if (parseGamepadInputJsonKey(it.value().toString(), inp))
        c.gamepadBindings.insert(it.key(), inp);
    }
  }
  if (obj.contains("stickMode") && obj["stickMode"].isString())
    c.stickMode = parseStickModeJsonKey(obj["stickMode"].toString());
  if (obj.contains("stickSensitivity") && obj["stickSensitivity"].isDouble())
    c.stickSensitivity = clampedSensitivity(obj["stickSensitivity"].toDouble());
  if (obj.contains("stickDeadzone") && obj["stickDeadzone"].isDouble())
    c.stickDeadzone = clampedDeadzone(obj["stickDeadzone"].toDouble());
  return c;
}

QJsonObject Controls::toJson() const {
  QJsonObject kb;
  for (auto it = keyboardBindings.constBegin(); it != keyboardBindings.constEnd(); ++it)
    kb.insert(it.key(), int(it.value()));
  QJsonObject gb;
  for (auto it = gamepadBindings.constBegin(); it != gamepadBindings.constEnd(); ++it)
    gb.insert(it.key(), gamepadInputJsonKey(it.value()));
  return QJsonObject{
      {"keyboardMappingEnabled", keyboardMappingEnabled},
      {"keyboardBindings", kb},
      {"gamepadEnabled", gamepadEnabled},
      {"gamepadBindings", gb},
      {"stickMode", stickModeJsonKey(stickMode)},
      {"stickSensitivity", clampedSensitivity(stickSensitivity)},
      {"stickDeadzone", clampedDeadzone(stickDeadzone)},
  };
}

bool Controls::hasKeyForButton(Button b) const {
  return keyboardBindings.contains(buttonJsonKey(b));
}

quint16 Controls::keyForButton(Button b) const {
  return keyboardBindings.value(buttonJsonKey(b), 0xFFFFu);
}

void Controls::setKeyForButton(Button b, quint16 carbonKey) {
  const QString target = buttonJsonKey(b);
  for (auto it = keyboardBindings.begin(); it != keyboardBindings.end();) {
    if (it.value() == carbonKey && it.key() != target)
      it = keyboardBindings.erase(it);
    else
      ++it;
  }
  keyboardBindings.insert(target, carbonKey);
}

void Controls::clearKeyForButton(Button b) {
  keyboardBindings.remove(buttonJsonKey(b));
}

bool Controls::buttonForQtKey(int qtKey, Button &outButton) const {
  const quint16 carbon = qtKeyToCarbon(qtKey);
  if (carbon == 0xFFFFu)
    return false;
  for (const auto &info : allButtons()) {
    auto it = keyboardBindings.constFind(QString::fromLatin1(info.key));
    if (it != keyboardBindings.constEnd() && it.value() == carbon) {
      outButton = info.button;
      return true;
    }
  }
  return false;
}

bool Controls::hasGamepadForButton(Button b) const {
  return gamepadBindings.contains(buttonJsonKey(b));
}

GamepadInput Controls::gamepadForButton(Button b) const {
  return gamepadBindings.value(buttonJsonKey(b), GamepadInput::ButtonA);
}

void Controls::setGamepadForButton(Button b, GamepadInput input) {
  const QString target = buttonJsonKey(b);
  for (auto it = gamepadBindings.begin(); it != gamepadBindings.end();) {
    if (it.value() == input && it.key() != target)
      it = gamepadBindings.erase(it);
    else
      ++it;
  }
  gamepadBindings.insert(target, input);
}

void Controls::clearGamepadForButton(Button b) {
  gamepadBindings.remove(buttonJsonKey(b));
}

void stickTrackballDelta(double x, double y, double deadzone, double sensitivity,
                         double &outDx, double &outDy) {
  outDx = 0.0;
  outDy = 0.0;
  const double d = Controls::clampedDeadzone(deadzone);
  const double s = Controls::clampedSensitivity(sensitivity);
  const double length = std::hypot(x, y);
  if (!(length > d) || length <= 0.0)
    return;
  const double clamped = std::min(length, 1.0);
  const double norm = (clamped - d) / std::max(1.0 - d, 0.001);
  const double speed = norm * norm * s * 14.0;
  outDx = (x / length) * speed;
  outDy = -(y / length) * speed;
}

// MARK: - Platform Physical Gamepad Polling

struct GamepadPoller::Impl {
#ifdef Q_OS_WIN
  struct XGamepad {
    WORD wButtons;
    BYTE bLeftTrigger;
    BYTE bRightTrigger;
    SHORT sThumbLX;
    SHORT sThumbLY;
    SHORT sThumbRX;
    SHORT sThumbRY;
  };
  struct XState {
    DWORD dwPacketNumber;
    XGamepad Gamepad;
  };
  using XInputGetStateFn = DWORD(WINAPI *)(DWORD, XState *);
  HMODULE xinputDll = nullptr;
  XInputGetStateFn xinputGetState = nullptr;
  bool triedLoad = false;

  void ensureLoaded() {
    if (triedLoad)
      return;
    triedLoad = true;
    xinputDll = LoadLibraryW(L"xinput1_4.dll");
    if (!xinputDll)
      xinputDll = LoadLibraryW(L"xinput9_1_0.dll");
    if (xinputDll) {
      xinputGetState = reinterpret_cast<XInputGetStateFn>(
          reinterpret_cast<void *>(GetProcAddress(xinputDll, "XInputGetState")));
    }
  }
  ~Impl() {
    if (xinputDll)
      FreeLibrary(xinputDll);
  }
#elif defined(Q_OS_LINUX)
  struct JsSlot {
    int fd = -1;
    QString name;
    bool buttons[32]{};
    double axes[16]{};
  };
  JsSlot jsSlots[4];
  QElapsedTimer rescanTimer;

  void closeSlot(int i) {
    if (jsSlots[i].fd >= 0) {
      ::close(jsSlots[i].fd);
      jsSlots[i].fd = -1;
      jsSlots[i].name.clear();
      std::fill(std::begin(jsSlots[i].buttons), std::end(jsSlots[i].buttons), false);
      std::fill(std::begin(jsSlots[i].axes), std::end(jsSlots[i].axes), 0.0);
    }
  }
  void scanIfNeeded() {
    if (rescanTimer.isValid() && rescanTimer.elapsed() < 2000)
      return;
    rescanTimer.restart();
    for (int i = 0; i < 4; ++i) {
      if (jsSlots[i].fd >= 0)
        continue;
      const QByteArray devPath = QString("/dev/input/js%1").arg(i).toLocal8Bit();
      int fd = ::open(devPath.constData(), O_RDONLY | O_NONBLOCK);
      if (fd >= 0) {
        char nameBuf[128] = "Game Controller";
        if (::ioctl(fd, JSIOCGNAME(sizeof(nameBuf)), nameBuf) < 0)
          std::strncpy(nameBuf, "Game Controller", sizeof(nameBuf) - 1);
        jsSlots[i].fd = fd;
        jsSlots[i].name = QString::fromUtf8(nameBuf).trimmed();
        if (jsSlots[i].name.isEmpty())
          jsSlots[i].name = QStringLiteral("Game Controller");
      }
    }
  }
  ~Impl() {
    for (int i = 0; i < 4; ++i)
      closeSlot(i);
  }
#endif
};

GamepadPoller::GamepadPoller() : impl(new Impl) {}
GamepadPoller::~GamepadPoller() { delete impl; }

QStringList GamepadPoller::connectedNames() {
  QStringList names;
#ifdef Q_OS_WIN
  impl->ensureLoaded();
  if (impl->xinputGetState) {
    for (DWORD i = 0; i < 4; ++i) {
      Impl::XState st{};
      if (impl->xinputGetState(i, &st) == 0)
        names << QString("XInput Controller %1").arg(i + 1);
    }
  }
#elif defined(Q_OS_LINUX)
  impl->scanIfNeeded();
  for (int i = 0; i < 4; ++i) {
    if (impl->jsSlots[i].fd >= 0)
      names << impl->jsSlots[i].name;
  }
#endif
  return names;
}

GamepadPoller::PollResult GamepadPoller::poll(const Controls &controls) {
  PollResult res;
  double totalDx = 0.0;
  double totalDy = 0.0;

#if defined(Q_OS_WIN) || defined(Q_OS_LINUX)
  auto collectPad = [&](const QSet<GamepadInput> &pressed, double lx, double ly,
                        double rx, double ry) {
    res.pressedInputs.unite(pressed);
    if (!controls.gamepadEnabled)
      return;
    for (const auto &info : allButtons()) {
      if (controls.hasGamepadForButton(info.button) &&
          pressed.contains(controls.gamepadForButton(info.button)))
        res.buttonMask |= info.bitMask;
    }
    double dx = 0.0, dy = 0.0;
    switch (controls.stickMode) {
    case StickMode::BothTrackball:
      stickTrackballDelta(lx, ly, controls.stickDeadzone,
                          controls.stickSensitivity, dx, dy);
      totalDx += dx;
      totalDy += dy;
      stickTrackballDelta(rx, ry, controls.stickDeadzone,
                          controls.stickSensitivity, dx, dy);
      totalDx += dx;
      totalDy += dy;
      break;
    case StickMode::LeftTrackball:
      stickTrackballDelta(lx, ly, controls.stickDeadzone,
                          controls.stickSensitivity, dx, dy);
      totalDx += dx;
      totalDy += dy;
      break;
    case StickMode::RightTrackball:
      stickTrackballDelta(rx, ry, controls.stickDeadzone,
                          controls.stickSensitivity, dx, dy);
      totalDx += dx;
      totalDy += dy;
      break;
    case StickMode::LeftDpadRightTrackball: {
      const double thresh = std::max(0.35, controls.stickDeadzone);
      if (lx < -thresh)
        res.buttonMask |= buttonBitMask(Button::DpadLeft);
      if (lx > thresh)
        res.buttonMask |= buttonBitMask(Button::DpadRight);
      if (ly > thresh)
        res.buttonMask |= buttonBitMask(Button::DpadUp);
      if (ly < -thresh)
        res.buttonMask |= buttonBitMask(Button::DpadDown);
      stickTrackballDelta(rx, ry, controls.stickDeadzone,
                          controls.stickSensitivity, dx, dy);
      totalDx += dx;
      totalDy += dy;
      break;
    }
    case StickMode::Disabled:
      break;
    }
  };
#else
  Q_UNUSED(controls);
#endif

#ifdef Q_OS_WIN
  impl->ensureLoaded();
  if (impl->xinputGetState) {
    for (DWORD i = 0; i < 4; ++i) {
      Impl::XState st{};
      if (impl->xinputGetState(i, &st) != 0)
        continue;
      const WORD b = st.Gamepad.wButtons;
      QSet<GamepadInput> pressed;
      if (b & 0x0001) pressed.insert(GamepadInput::DpadUp);
      if (b & 0x0002) pressed.insert(GamepadInput::DpadDown);
      if (b & 0x0004) pressed.insert(GamepadInput::DpadLeft);
      if (b & 0x0008) pressed.insert(GamepadInput::DpadRight);
      if (b & 0x0010) pressed.insert(GamepadInput::ButtonMenu);
      if (b & 0x0020) pressed.insert(GamepadInput::ButtonOptions);
      if (b & 0x0040) pressed.insert(GamepadInput::LeftThumbstickButton);
      if (b & 0x0080) pressed.insert(GamepadInput::RightThumbstickButton);
      if (b & 0x0100) pressed.insert(GamepadInput::LeftShoulder);
      if (b & 0x0200) pressed.insert(GamepadInput::RightShoulder);
      if (b & 0x1000) pressed.insert(GamepadInput::ButtonA);
      if (b & 0x2000) pressed.insert(GamepadInput::ButtonB);
      if (b & 0x4000) pressed.insert(GamepadInput::ButtonX);
      if (b & 0x8000) pressed.insert(GamepadInput::ButtonY);
      if (st.Gamepad.bLeftTrigger > 64) pressed.insert(GamepadInput::LeftTrigger);
      if (st.Gamepad.bRightTrigger > 64) pressed.insert(GamepadInput::RightTrigger);

      const double lx = std::clamp(double(st.Gamepad.sThumbLX) / 32767.0, -1.0, 1.0);
      const double ly = std::clamp(double(st.Gamepad.sThumbLY) / 32767.0, -1.0, 1.0);
      const double rx = std::clamp(double(st.Gamepad.sThumbRX) / 32767.0, -1.0, 1.0);
      const double ry = std::clamp(double(st.Gamepad.sThumbRY) / 32767.0, -1.0, 1.0);
      collectPad(pressed, lx, ly, rx, ry);
    }
  }
#elif defined(Q_OS_LINUX)
  impl->scanIfNeeded();
  for (int i = 0; i < 4; ++i) {
    if (impl->jsSlots[i].fd < 0)
      continue;
    struct js_event ev{};
    for (;;) {
      const ssize_t n = ::read(impl->jsSlots[i].fd, &ev, sizeof(ev));
      if (n == sizeof(ev)) {
        const unsigned int type = ev.type & ~JS_EVENT_INIT;
        if (type == JS_EVENT_BUTTON && ev.number < 32)
          impl->jsSlots[i].buttons[ev.number] = (ev.value != 0);
        else if (type == JS_EVENT_AXIS && ev.number < 16)
          impl->jsSlots[i].axes[ev.number] = std::clamp(double(ev.value) / 32767.0, -1.0, 1.0);
      } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
        break;
      } else {
        impl->closeSlot(i);
        break;
      }
    }
    if (impl->jsSlots[i].fd < 0)
      continue;
    const auto &bt = impl->jsSlots[i].buttons;
    const auto &ax = impl->jsSlots[i].axes;
    QSet<GamepadInput> pressed;
    if (bt[0]) pressed.insert(GamepadInput::ButtonA);
    if (bt[1]) pressed.insert(GamepadInput::ButtonB);
    if (bt[2]) pressed.insert(GamepadInput::ButtonX);
    if (bt[3]) pressed.insert(GamepadInput::ButtonY);
    if (bt[4]) pressed.insert(GamepadInput::LeftShoulder);
    if (bt[5]) pressed.insert(GamepadInput::RightShoulder);
    if (bt[6]) pressed.insert(GamepadInput::ButtonOptions);
    if (bt[7]) pressed.insert(GamepadInput::ButtonMenu);
    if (bt[8]) pressed.insert(GamepadInput::ButtonHome);
    if (bt[9]) pressed.insert(GamepadInput::LeftThumbstickButton);
    if (bt[10]) pressed.insert(GamepadInput::RightThumbstickButton);
    if (ax[6] < -0.5) pressed.insert(GamepadInput::DpadLeft);
    if (ax[6] > 0.5) pressed.insert(GamepadInput::DpadRight);
    if (ax[7] < -0.5) pressed.insert(GamepadInput::DpadUp);
    if (ax[7] > 0.5) pressed.insert(GamepadInput::DpadDown);
    if (ax[2] > 0.25) pressed.insert(GamepadInput::LeftTrigger);
    if (ax[5] > 0.25) pressed.insert(GamepadInput::RightTrigger);

    // Linux joydev Y axes are negative when pushed up; negate to match Cocoa/XInput (+up).
    collectPad(pressed, ax[0], -ax[1], ax[3], -ax[4]);
  }
#endif

  res.trackballDx = totalDx;
  res.trackballDy = totalDy;
  return res;
}

// MARK: - Archive.org Pippin Game Catalog & Downloader

QString GameEntry::safeBaseFileName() const {
  QString s = displayName;
  s.replace(QRegularExpression("[/\\\\:*?\"<>|\\x00-\\x1f]"), "-");
  s = s.trimmed();
  while (s.startsWith('.'))
    s.remove(0, 1);
  if (s.isEmpty())
    s = QStringLiteral("Pippin Disc");
  return s.left(80).trimmed();
}

QString GameEntry::localIsoPath() const {
  return mediaDirectory() + "/" + safeBaseFileName() + " (Pippin).iso";
}

bool GameEntry::isInstalledLocally() const {
  const QFileInfo fi(localIsoPath());
  return fi.isFile() && fi.size() >= 2048 && (fi.size() % 2048) == 0;
}

bool GameEntry::matches(const QString &query, const QString &regionFilter) const {
  if (!regionFilter.isEmpty() && regionFilter != QLatin1String("All Regions") &&
      region != regionFilter)
    return false;
  const QString q = query.trimmed();
  if (q.isEmpty())
    return true;
  return displayName.contains(q, Qt::CaseInsensitive) ||
         title.contains(q, Qt::CaseInsensitive) ||
         region.contains(q, Qt::CaseInsensitive) ||
         sourceLabel.contains(q, Qt::CaseInsensitive);
}

QString mediaDirectory() {
  const QString dir = Model::dataDirectory() + "/Media";
  QDir().mkpath(dir);
  return dir;
}

QString pippinDownloadsCacheDirectory() {
  if (!qEnvironmentVariableIsEmpty("CLASSICMAC_TEST_HOME")) {
    const QString d = Model::dataDirectory() + "/PippinDownloads";
    QDir().mkpath(d);
    return d;
  }
  const QString base =
      QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
  const QString dir = (base.isEmpty() ? Model::dataDirectory() : base) + "/PippinDownloads";
  QDir().mkpath(dir);
  return dir;
}

QList<GameEntry> parseArchiveFiles(const QByteArray &jsonData,
                                   const QString &collection,
                                   const QString &sourceLabel) {
  if (jsonData.size() > kMaxCatalogBytes)
    fail("Pippin catalog response exceeded size limit.");
  QJsonParseError err;
  const QJsonDocument doc = QJsonDocument::fromJson(jsonData, &err);
  if (err.error != QJsonParseError::NoError || !doc.isObject())
    fail("Invalid Pippin game catalog JSON.");

  const QJsonObject root = doc.object();
  QList<GameEntry> out;

  if (root.contains("games") && root["games"].isArray()) {
    for (const auto &v : root["games"].toArray()) {
      const QJsonObject o = v.toObject();
      const QString dl = o["downloadURL"].toString();
      const qint64 bytes = qint64(o["archiveBytes"].toDouble());
      if (!isSecureHttpsUrl(QUrl(dl)) || bytes < kMinDiscBytes || bytes > kMaxDiscBytes)
        continue;
      GameEntry e;
      e.title = o["title"].toString();
      e.displayName = o.value("displayName").toString(e.title);
      e.region = o.value("region").toString(detectRegion(e.displayName));
      e.sourceLabel = o.value("sourceLabel").toString(sourceLabel);
      e.collection = o.value("collection").toString(collection);
      e.fileName = o.value("fileName").toString(QUrl(dl).fileName());
      e.id = o.value("id").toString(e.collection + "/" + e.fileName);
      e.downloadUrl = dl;
      e.archiveBytes = bytes;
      e.sha1 = o["sha1"].toString().trimmed().toLower();
      e.suggestedVideoOut =
          (e.region == QLatin1String("Europe")) ? QStringLiteral("pal")
                                                : QStringLiteral("ntsc");
      e.featuredRank = computeFeaturedRank(e.displayName);
      out.append(e);
    }
    return out;
  }

  const QJsonArray result = root["result"].toArray();
  out.reserve(result.size());
  static const QRegularExpression sha1Re("^[a-f0-9]{40}$");

  for (const auto &val : result) {
    const QJsonObject rec = val.toObject();
    if (rec["source"].toString() != QLatin1String("original"))
      continue;
    const QJsonValue privVal = rec["private"];
    if (privVal.toBool(false) ||
        privVal.toString().compare(QLatin1String("true"), Qt::CaseInsensitive) == 0)
      continue;
    const QString name = rec["name"].toString();
    if (name.isEmpty() || name.contains('/') || name.contains('\\') ||
        !name.endsWith(QLatin1String(".zip"), Qt::CaseInsensitive) ||
        name.contains(QLatin1String("[BIOS]"), Qt::CaseInsensitive))
      continue;

    const QJsonValue szVal = rec["size"];
    const qint64 size = szVal.isString() ? szVal.toString().toLongLong()
                                         : qint64(szVal.toDouble());
    if (size < kMinDiscBytes || size > kMaxDiscBytes)
      continue;

    GameEntry e;
    e.collection = collection;
    e.sourceLabel = sourceLabel;
    e.fileName = name;
    e.id = collection + "/" + name;
    e.displayName = name.left(name.size() - 4);
    e.title = cleanTitleFromFile(name);
    if (e.title.isEmpty())
      e.title = e.displayName;
    e.region = detectRegion(e.displayName);
    e.downloadUrl = buildArchiveDownloadUrl(collection, name);
    e.archiveBytes = size;
    const QString sha = rec["sha1"].toString().trimmed().toLower();
    if (sha1Re.match(sha).hasMatch())
      e.sha1 = sha;
    e.suggestedVideoOut = (e.region == QLatin1String("Europe"))
                              ? QStringLiteral("pal")
                              : QStringLiteral("ntsc");
    e.featuredRank = computeFeaturedRank(e.displayName);
    out.append(e);
  }
  return out;
}

QList<GameEntry> mergeAndSortGames(const QList<QList<GameEntry>> &lists) {
  QMap<QString, GameEntry> byKey;
  static const QRegularExpression nonAlnum("[^a-z0-9]+");
  for (const auto &list : lists) {
    for (const auto &entry : list) {
      QString norm = entry.title.toLower().remove(nonAlnum);
      if (norm.isEmpty())
        norm = entry.displayName.toLower();
      const QString key = norm + "|" + entry.region;
      if (byKey.contains(key)) {
        if (byKey[key].sourceLabel != QLatin1String("Redump") &&
            entry.sourceLabel == QLatin1String("Redump")) {
          byKey[key] = entry;
        }
      } else {
        byKey.insert(key, entry);
      }
    }
  }

  QList<GameEntry> sorted = byKey.values();
  std::sort(sorted.begin(), sorted.end(), [](const GameEntry &a, const GameEntry &b) {
    if (a.featuredRank != b.featuredRank)
      return a.featuredRank < b.featuredRank;
    const int cmp = QString::localeAwareCompare(a.displayName, b.displayName);
    if (cmp != 0)
      return cmp < 0;
    return a.id < b.id;
  });
  return sorted;
}

QList<GameEntry> fetchGameCatalog(std::atomic_bool &cancel) {
  struct Feed {
    QString url;
    QString collection;
    QString sourceLabel;
  };
  QList<Feed> feeds;
  const QString overrideUrl =
      qEnvironmentVariable("CLASSICMAC_PIPPIN_GAMES_URL").trimmed();
  if (!overrideUrl.isEmpty()) {
    requireSecureHttps(overrideUrl);
    feeds << Feed{overrideUrl, QStringLiteral("custom"), QStringLiteral("Archive.org")};
  } else {
    feeds << Feed{QStringLiteral("https://archive.org/metadata/bandai-pippin-redump/files"),
                  QStringLiteral("bandai-pippin-redump"), QStringLiteral("Redump")}
          << Feed{QStringLiteral("https://archive.org/metadata/non-redump_apple-bandai_pippin/files"),
                  QStringLiteral("non-redump_apple-bandai_pippin"), QStringLiteral("Archive.org")};
  }

  QList<QList<GameEntry>> parsed;
  QString firstError;
  for (const auto &feed : feeds) {
    if (cancel)
      fail("Canceled loading Pippin catalog.");
    try {
      QByteArray payload;
      httpRequest(
          QUrl(feed.url), {}, kMaxCatalogBytes, cancel,
          [](QNetworkReply *r) {
            const int st = r->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
            if (st < 200 || st >= 300)
              fail(QString("Server returned HTTP %1.").arg(st));
          },
          [&](QByteArray chunk) { payload.append(chunk); },
          45000);
      parsed.append(parseArchiveFiles(payload, feed.collection, feed.sourceLabel));
    } catch (const std::exception &e) {
      if (firstError.isEmpty())
        firstError = QString::fromUtf8(e.what());
      if (cancel)
        throw;
    }
  }

  const QList<GameEntry> merged = mergeAndSortGames(parsed);
  if (merged.isEmpty() && !firstError.isEmpty())
    fail("Could not load Pippin games from archive.org: " + firstError);
  return merged;
}

QString downloadAndExtractGame(const GameEntry &entry, std::atomic_bool &cancel,
                               const Library::Progress &progress,
                               const QString &customCacheDir,
                               const QString &customDestIso) {
  const QString destIso =
      customDestIso.isEmpty() ? entry.localIsoPath() : customDestIso;
  const QFileInfo existingInfo(destIso);
  if (existingInfo.isFile() && existingInfo.size() >= 2048 &&
      (existingInfo.size() % 2048) == 0)
    return destIso;

  const QUrl url = requireSecureHttps(entry.downloadUrl);
  const QString cacheDir =
      customCacheDir.isEmpty() ? pippinDownloadsCacheDirectory() : customCacheDir;
  if (!QDir().mkpath(cacheDir) ||
      !QDir().mkpath(QFileInfo(destIso).absolutePath()))
    fail("Could not create Pippin download folders.");

  const QString key = entry.sha1.isEmpty() ? entry.safeBaseFileName() : entry.sha1;
  const QString partPath = cacheDir + "/" + key + ".zip.part";

  QFile partFile(partPath);
  qint64 existingOffset = partFile.exists() ? partFile.size() : 0;
  if (entry.archiveBytes > 0 && existingOffset > entry.archiveBytes) {
    partFile.remove();
    existingOffset = 0;
  }

  if (existingOffset < entry.archiveBytes || entry.archiveBytes <= 0) {
    if (!partFile.open(QFile::ReadWrite) || !partFile.seek(existingOffset))
      fail("Could not open Pippin download cache file.");
    if (progress)
      progress("Connecting", existingOffset, entry.archiveBytes);

    qint64 offset = existingOffset;
    const QByteArray range =
        offset > 0 ? ("bytes=" + QByteArray::number(offset) + "-") : QByteArray();

    httpRequest(
        url, range, entry.archiveBytes > 0 ? entry.archiveBytes + 65536 : kMaxDiscBytes,
        cancel,
        [&](QNetworkReply *reply) {
          const int st =
              reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
          if (offset > 0 && st == 206) {
            return;
          } else if (st >= 200 && st < 300) {
            offset = 0;
            partFile.resize(0);
            partFile.seek(0);
          } else {
            fail(QString("Archive.org returned HTTP %1.").arg(st));
          }
        },
        [&](QByteArray chunk) {
          if (entry.archiveBytes > 0 && offset + chunk.size() > entry.archiveBytes)
            fail("Downloaded Pippin archive exceeded catalog size.");
          if (partFile.write(chunk) != chunk.size())
            fail("Failed writing downloaded Pippin archive.");
          offset += chunk.size();
          if (progress)
            progress("Downloading", offset, entry.archiveBytes);
        },
        0);

    partFile.flush();
    partFile.close();
    if (entry.archiveBytes > 0 && offset != entry.archiveBytes)
      fail("The download ended early. Retry to resume.");
  }

  if (cancel)
    fail("Download paused. Retry to resume.");

  if (!entry.sha1.isEmpty()) {
    QFile readPart(partPath);
    if (!readPart.open(QFile::ReadOnly))
      fail("Could not open downloaded Pippin archive for SHA-1 verification.");
    QCryptographicHash hasher(QCryptographicHash::Sha1);
    qint64 checked = 0;
    const qint64 total = readPart.size();
    while (!readPart.atEnd()) {
      if (cancel)
        fail("Verification canceled.");
      const QByteArray buf = readPart.read(1048576);
      if (buf.isEmpty() && readPart.error() != QFile::NoError)
        fail("Failed reading downloaded Pippin archive.");
      hasher.addData(buf);
      checked += buf.size();
      if (progress)
        progress("Verifying SHA-1", checked, total);
    }
    readPart.close();
    if (QString::fromLatin1(hasher.result().toHex()) != entry.sha1.toLower()) {
      QFile::remove(partPath);
      fail("Downloaded Pippin archive failed SHA-1 verification and was removed.");
    }
  }

  BridgeCtx bridge{&cancel, progress, QStringLiteral("Extracting ISO")};
  char errBuf[512] = {0};
  const QByteArray zipUtf8 = partPath.toUtf8();
  const QByteArray isoUtf8 = destIso.toUtf8();
  if (!cm_extract_pippin_zip_to_iso(zipUtf8.constData(), isoUtf8.constData(),
                                    cProgressTrampoline, cCancelTrampoline,
                                    &bridge, errBuf, sizeof(errBuf))) {
    fail(QString::fromUtf8(errBuf));
  }

  QFile::remove(partPath);
  return destIso;
}

namespace {

struct CueTrackEntry {
  int trackNumber = 0;
  QString mode;
  bool isAudio = false;
  int sectorSize = 2352;
  QString filePath;
  int pregapFrames = 0;
  int index00Frames = -1;
  int index01Frames = 0;
  bool hasIndex01 = false;
};

int parseCueMsfFrames(const QString &token, bool *ok = nullptr) {
  const QStringList parts = token.split(':');
  if (parts.size() != 3) {
    if (ok) *ok = false;
    return 0;
  }
  bool okM = false, okS = false, okF = false;
  const int mm = parts[0].toInt(&okM);
  const int ss = parts[1].toInt(&okS);
  const int ff = parts[2].toInt(&okF);
  if (!okM || !okS || !okF || mm < 0 || ss < 0 || ss >= 60 || ff < 0 || ff >= 75) {
    if (ok) *ok = false;
    return 0;
  }
  if (ok) *ok = true;
  return (mm * 60 + ss) * 75 + ff;
}

QString formatCueMsfFrames(int totalFrames) {
  const int clamped = std::max(0, totalFrames);
  const int mm = clamped / (60 * 75);
  const int rem = clamped % (60 * 75);
  const int ss = rem / 75;
  const int ff = rem % 75;
  return QString("%1:%2:%3")
      .arg(mm, 2, 10, QLatin1Char('0'))
      .arg(ss, 2, 10, QLatin1Char('0'))
      .arg(ff, 2, 10, QLatin1Char('0'));
}

QString extractCueFileToken(const QString &trimmedLine) {
  const qsizetype q1 = trimmedLine.indexOf('"');
  if (q1 >= 0) {
    const qsizetype q2 = trimmedLine.indexOf('"', q1 + 1);
    if (q2 > q1) {
      return trimmedLine.mid(q1 + 1, q2 - q1 - 1);
    }
  }
  const QStringList parts = trimmedLine.split(QRegularExpression("\\s+"), Qt::SkipEmptyParts);
  return parts.size() >= 2 ? parts[1] : QString();
}

QList<CueTrackEntry> parseCueFile(const QString &cuePath, QString *errorOut = nullptr) {
  QFile f(cuePath);
  if (!f.open(QFile::ReadOnly)) {
    if (errorOut) *errorOut = "Could not open .cue file.";
    return {};
  }
  const QString text = QString::fromUtf8(f.readAll());
  const QDir baseDir = QFileInfo(cuePath).absoluteDir();
  QString currentFile;
  QList<CueTrackEntry> tracks;

  for (const QString &rawLine : text.split(QRegularExpression("\\r?\\n"))) {
    const QString trimmed = rawLine.trimmed();
    if (trimmed.isEmpty()) continue;
    const QString upper = trimmed.toUpper();

    if (upper.startsWith("FILE ")) {
      const QString name = extractCueFileToken(trimmed);
      if (name.isEmpty()) continue;
      const QString candidate = baseDir.filePath(name);
      if (!QFileInfo::exists(candidate)) {
        if (errorOut) {
          *errorOut = QString("Could not locate track file '%1' referenced by .cue.").arg(name);
        }
        return {};
      }
      currentFile = candidate;
      continue;
    }

    if (upper.startsWith("TRACK ")) {
      const QStringList parts = trimmed.split(QRegularExpression("\\s+"), Qt::SkipEmptyParts);
      if (parts.size() < 3) continue;
      bool okNum = false;
      const int num = parts[1].toInt(&okNum);
      if (!okNum) continue;
      if (currentFile.isEmpty()) {
        if (errorOut) *errorOut = "Track appeared before FILE in .cue.";
        return {};
      }
      CueTrackEntry entry;
      entry.trackNumber = num;
      entry.mode = parts[2].toUpper();
      entry.isAudio = (entry.mode == "AUDIO");
      if (entry.mode.endsWith("/2048")) {
        entry.sectorSize = 2048;
      } else if (entry.mode.endsWith("/2352") || entry.isAudio) {
        entry.sectorSize = 2352;
      } else {
        if (errorOut) *errorOut = QString("Unsupported CUE track mode %1.").arg(entry.mode);
        return {};
      }
      entry.filePath = currentFile;
      tracks.append(entry);
      continue;
    }

    if (tracks.isEmpty()) continue;
    CueTrackEntry &last = tracks.last();

    if (upper.startsWith("PREGAP ")) {
      const QStringList parts = trimmed.split(QRegularExpression("\\s+"), Qt::SkipEmptyParts);
      bool okMsf = false;
      if (parts.size() >= 2) {
        const int frames = parseCueMsfFrames(parts[1], &okMsf);
        if (okMsf) last.pregapFrames += frames;
      }
    } else if (upper.startsWith("INDEX ")) {
      const QStringList parts = trimmed.split(QRegularExpression("\\s+"), Qt::SkipEmptyParts);
      bool okIdx = false, okMsf = false;
      if (parts.size() >= 3) {
        const int idxNum = parts[1].toInt(&okIdx);
        const int frames = parseCueMsfFrames(parts[2], &okMsf);
        if (okIdx && okMsf) {
          if (idxNum == 0) {
            last.index00Frames = frames;
            if (!last.hasIndex01) last.index01Frames = frames;
          } else if (idxNum == 1) {
            last.index01Frames = frames;
            last.hasIndex01 = true;
          }
        }
      }
    }
  }

  if (tracks.isEmpty() && errorOut && errorOut->isEmpty()) {
    *errorOut = "No tracks found in .cue file.";
  }
  return tracks;
}

QString findMultiTrackCue(const QString &sourcePath, QList<CueTrackEntry> *tracksOut) {
  const QFileInfo fi(sourcePath);
  const QString ext = fi.suffix().toLower();
  QStringList candidates;
  if (ext == "cue") {
    candidates << sourcePath;
  } else if (ext == "bin" || ext == "img" || ext == "iso") {
    candidates << fi.absoluteDir().filePath(fi.completeBaseName() + ".cue");
    candidates << (sourcePath + ".cue");
  }
  for (const QString &cand : candidates) {
    if (!QFileInfo::exists(cand)) continue;
    QString err;
    const QList<CueTrackEntry> parsed = parseCueFile(cand, &err);
    if (!parsed.isEmpty()) {
      bool hasAudio = false;
      for (const CueTrackEntry &t : parsed) {
        if (t.isAudio) { hasAudio = true; break; }
      }
      if (parsed.size() > 1 || hasAudio) {
        if (tracksOut) *tracksOut = parsed;
        return cand;
      }
    }
  }
  return {};
}

void removeCueSidecars(const QString &destIsoPath) {
  QFile::remove(destIsoPath + ".cue");
  QFile::remove(destIsoPath + ".cdda");
}

void convertMultiTrackCueToIso(const QList<CueTrackEntry> &tracks,
                               const QString &destIsoPath,
                               std::atomic_bool &cancel,
                               const Library::Progress &progress) {
  qsizetype dataIdx = -1;
  for (qsizetype i = 0; i < tracks.size(); ++i) {
    if (!tracks[i].isAudio) {
      dataIdx = i;
      break;
    }
  }
  if (dataIdx < 0) fail("No data track found in .cue file.");

  QHash<QString, qint64> fileSizes;
  qint64 totalBytes = 0;
  for (const CueTrackEntry &t : tracks) {
    if (!fileSizes.contains(t.filePath)) {
      const qint64 sz = QFileInfo(t.filePath).size();
      fileSizes.insert(t.filePath, sz);
      totalBytes += sz;
    }
  }
  qint64 processedBytes = 0;
  if (progress) progress("Converting disc", 0, totalBytes);

  const CueTrackEntry &dataTrack = tracks[dataIdx];
  const qint64 dataFileBytes = fileSizes.value(dataTrack.filePath);
  if (dataFileBytes < dataTrack.sectorSize || (dataFileBytes % dataTrack.sectorSize) != 0) {
    fail("Unsupported data track sector alignment in .cue file.");
  }
  const int dataFileTotalSectors = static_cast<int>(dataFileBytes / dataTrack.sectorSize);
  const int dataStartSector = dataTrack.index01Frames;
  int dataEndSector = dataFileTotalSectors;
  if (dataIdx + 1 < tracks.size() && tracks[dataIdx + 1].filePath == dataTrack.filePath) {
    const CueTrackEntry &next = tracks[dataIdx + 1];
    const int boundary = next.index00Frames >= 0 ? next.index00Frames : next.index01Frames;
    dataEndSector = std::min(dataFileTotalSectors, boundary);
  }
  if (dataEndSector <= dataStartSector) {
    fail("Data track is empty in .cue file.");
  }

  const QFileInfo destInfo(destIsoPath);
  const QString isoTmp = destInfo.absoluteDir().filePath(
      QString(".%1.tmp.%2").arg(destInfo.fileName(), QUuid::createUuid().toString(QUuid::WithoutBraces)));
  const QString cddaPath = destIsoPath + ".cdda";
  const QString cddaTmp = destInfo.absoluteDir().filePath(
      QString(".%1.tmp.%2").arg(QFileInfo(cddaPath).fileName(), QUuid::createUuid().toString(QUuid::WithoutBraces)));

  auto cleanup = [&]() {
    QFile::remove(isoTmp);
    QFile::remove(cddaTmp);
  };

  try {
    QFile dataIn(dataTrack.filePath);
    if (!dataIn.open(QFile::ReadOnly) ||
        !dataIn.seek(static_cast<qint64>(dataStartSector) * dataTrack.sectorSize)) {
      fail("Could not open data track for reading.");
    }
    QFile isoOut(isoTmp);
    if (!isoOut.open(QFile::WriteOnly | QFile::Truncate)) {
      fail("Could not create temporary ISO output.");
    }

    int remaining = dataEndSector - dataStartSector;
    int payloadOffset = (dataTrack.sectorSize == 2048) ? 0 : -1;
    QByteArray inBuf;
    QByteArray outBuf;
    while (remaining > 0) {
      if (cancel) fail("Conversion canceled.");
      const int batch = std::min(256, remaining);
      inBuf.resize(batch * dataTrack.sectorSize);
      const qint64 got = dataIn.read(inBuf.data(), inBuf.size());
      if (got != inBuf.size()) fail("Unexpected EOF reading data track.");

      if (dataTrack.sectorSize == 2048) {
        if (isoOut.write(inBuf) != inBuf.size()) fail("Failed writing ISO track.");
      } else {
        if (payloadOffset < 0) {
          const quint8 modeByte = static_cast<quint8>(inBuf.at(15));
          payloadOffset = (modeByte == 2 || dataTrack.mode.contains("MODE2")) ? 24 : 16;
        }
        outBuf.resize(batch * 2048);
        for (int i = 0; i < batch; ++i) {
          std::memcpy(outBuf.data() + i * 2048,
                      inBuf.constData() + i * 2352 + payloadOffset, 2048);
        }
        if (isoOut.write(outBuf) != outBuf.size()) fail("Failed writing ISO track.");
      }
      remaining -= batch;
      processedBytes += got;
      if (progress) progress("Converting disc", std::min(processedBytes, totalBytes), totalBytes);
    }
    isoOut.flush();
    isoOut.close();

    QStringList cueLines;
    cueLines << QString("FILE \"%1\" BINARY").arg(destInfo.fileName())
             << QString("  TRACK %1 MODE1/2048").arg(dataTrack.trackNumber, 2, 10, QLatin1Char('0'))
             << "    INDEX 01 00:00:00";

    bool hasAudio = false;
    for (const CueTrackEntry &t : tracks) {
      if (t.isAudio) { hasAudio = true; break; }
    }

    if (hasAudio) {
      cueLines << QString("FILE \"%1\" BINARY").arg(QFileInfo(cddaPath).fileName());
      QFile cddaOut(cddaTmp);
      if (!cddaOut.open(QFile::WriteOnly | QFile::Truncate)) {
        fail("Could not create temporary CD-DA output.");
      }
      int cddaCursor = 0;
      for (qsizetype i = 0; i < tracks.size(); ++i) {
        const CueTrackEntry &t = tracks[i];
        if (!t.isAudio) continue;
        const qint64 fBytes = fileSizes.value(t.filePath);
        if ((fBytes % 2352) != 0) {
          fail(QString("Audio track %1 is not 2352-byte sector aligned.").arg(t.trackNumber));
        }
        const int fTotal = static_cast<int>(fBytes / 2352);
        const int startSec = t.index00Frames >= 0 ? t.index00Frames : t.index01Frames;
        int endSec = fTotal;
        if (i + 1 < tracks.size() && tracks[i + 1].filePath == t.filePath) {
          const CueTrackEntry &next = tracks[i + 1];
          const int boundary = next.index00Frames >= 0 ? next.index00Frames : next.index01Frames;
          endSec = std::min(fTotal, boundary);
        }
        const int sectorCount = std::max(0, endSec - startSec);

        cueLines << QString("  TRACK %1 AUDIO").arg(t.trackNumber, 2, 10, QLatin1Char('0'));
        if (t.pregapFrames > 0) {
          cueLines << QString("    PREGAP %1").arg(formatCueMsfFrames(t.pregapFrames));
        }
        if (t.index00Frames >= 0 && t.index00Frames < t.index01Frames) {
          cueLines << QString("    INDEX 00 %1").arg(formatCueMsfFrames(cddaCursor));
          cueLines << QString("    INDEX 01 %1").arg(
              formatCueMsfFrames(cddaCursor + (t.index01Frames - t.index00Frames)));
        } else {
          cueLines << QString("    INDEX 01 %1").arg(formatCueMsfFrames(cddaCursor));
        }

        if (sectorCount > 0) {
          QFile aIn(t.filePath);
          if (!aIn.open(QFile::ReadOnly) || !aIn.seek(static_cast<qint64>(startSec) * 2352)) {
            fail(QString("Could not open audio track %1.").arg(t.trackNumber));
          }
          int left = sectorCount;
          while (left > 0) {
            if (cancel) fail("Conversion canceled.");
            const int batch = std::min(256, left);
            inBuf.resize(batch * 2352);
            const qint64 got = aIn.read(inBuf.data(), inBuf.size());
            if (got != inBuf.size()) fail("Unexpected EOF reading audio track.");
            if (cddaOut.write(inBuf) != inBuf.size()) fail("Failed writing CD-DA audio track.");
            left -= batch;
            processedBytes += got;
            if (progress) progress("Converting disc", std::min(processedBytes, totalBytes), totalBytes);
          }
          cddaCursor += sectorCount;
        }
      }
      cddaOut.flush();
      cddaOut.close();
    }

    QFile::remove(destIsoPath);
    if (!QFile::rename(isoTmp, destIsoPath)) {
      fail("Could not move converted ISO into place.");
    }
    if (hasAudio) {
      QFile::remove(cddaPath);
      if (!QFile::rename(cddaTmp, cddaPath)) {
        fail("Could not move CD-DA sidecar into place.");
      }
      QSaveFile cueOut(destIsoPath + ".cue");
      if (!cueOut.open(QFile::WriteOnly | QFile::Truncate) ||
          cueOut.write((cueLines.join("\n") + "\n").toUtf8()) < 0 ||
          !cueOut.commit()) {
        fail("Could not write sidecar .cue file.");
      }
    } else {
      removeCueSidecars(destIsoPath);
    }
    if (progress) progress("Converting disc", totalBytes, totalBytes);
  } catch (...) {
    cleanup();
    throw;
  }
}

} // namespace

QString convertLocalDisc(const QString &sourcePath, const QString &destIsoPath,
                         std::atomic_bool &cancel,
                         const Library::Progress &progress) {
  if (!QDir().mkpath(QFileInfo(destIsoPath).absolutePath()))
    fail("Could not create Media directory.");
  QList<CueTrackEntry> multiTracks;
  const QString multiCue = findMultiTrackCue(sourcePath, &multiTracks);
  if (!multiCue.isEmpty()) {
    convertMultiTrackCueToIso(multiTracks, destIsoPath, cancel, progress);
    return destIsoPath;
  }
  removeCueSidecars(destIsoPath);
  BridgeCtx bridge{&cancel, progress, QStringLiteral("Converting disc")};
  char errBuf[512] = {0};
  const QByteArray srcUtf8 = sourcePath.toUtf8();
  const QByteArray dstUtf8 = destIsoPath.toUtf8();
  if (!cm_convert_raw_bin_to_iso(srcUtf8.constData(), dstUtf8.constData(),
                                 cProgressTrampoline, cCancelTrampoline,
                                 &bridge, errBuf, sizeof(errBuf))) {
    fail(QString::fromUtf8(errBuf));
  }
  return destIsoPath;
}

// MARK: - ControlsWidget

ControlsWidget::ControlsWidget(const Controls &initial, QWidget *parent)
    : QWidget(parent), current(initial) {
  setObjectName("pippinControlsWidget");
  auto *outer = new QVBoxLayout(this);
  outer->setContentsMargins(0, 0, 0, 0);
  outer->setSpacing(8);

  auto *togglesRow = new QHBoxLayout;
  togglesRow->setSpacing(12);
  kbdEnableCheck = new PButton("Map keyboard keys", this);
  kbdEnableCheck->toggleButton = true;
  kbdEnableCheck->setCheckable(true);
  padEnableCheck = new PButton("Enable game controller", this);
  padEnableCheck->toggleButton = true;
  padEnableCheck->setCheckable(true);
  togglesRow->addWidget(kbdEnableCheck);
  togglesRow->addWidget(padEnableCheck);
  togglesRow->addStretch();
  outer->addLayout(togglesRow);

  auto *ctrlRow = new QHBoxLayout;
  ctrlRow->setSpacing(6);
  ctrlRow->addWidget(label("Controller:", this, "small"));
  controllerLabel = label("", this, "small", true);
  controllerLabel->ink = 0xff555555;
  ctrlRow->addWidget(controllerLabel, 1);
  outer->addLayout(ctrlRow);

  auto *stickRow = new QHBoxLayout;
  stickRow->setSpacing(8);
  stickRow->addWidget(label("Sticks:", this, "small"));
  stickModeCombo = new PCombo(this);
  for (const auto &item : allStickModes())
    stickModeCombo->addItem(item.second, stickModeJsonKey(item.first));
  stickRow->addWidget(stickModeCombo, 1);
  stickRow->addWidget(label("Speed:", this, "small"));
  speedCombo = new PCombo(this);
  for (const auto &sp : QList<QPair<double, QString>>{
           {0.5, "0.5× (Slow)"},
           {0.75, "0.75×"},
           {1.0, "1.0× (Default)"},
           {1.5, "1.5×"},
           {2.0, "2.0× (Fast)"},
           {2.5, "2.5×"},
       }) {
    speedCombo->addItem(sp.second, sp.first);
  }
  stickRow->addWidget(speedCombo);
  outer->addLayout(stickRow);

  auto *hdrRow = new QHBoxLayout;
  hdrRow->setSpacing(8);
  auto *hBtn = label("AppleJack Button", this, "small");
  hBtn->setFixedWidth(134);
  hBtn->ink = 0xff555555;
  auto *hKey = label("Keyboard Key", this, "small");
  hKey->setFixedWidth(138);
  hKey->ink = 0xff555555;
  auto *hPad = label("Game Controller", this, "small");
  hPad->ink = 0xff555555;
  hdrRow->addWidget(hBtn);
  hdrRow->addWidget(hKey);
  hdrRow->addWidget(hPad, 1);
  outer->addLayout(hdrRow);

  auto *scroll = new QScrollArea(this);
  scroll->setWidgetResizable(true);
  scroll->setFrameShape(QFrame::Box);
  scroll->setLineWidth(1);
  scroll->setMinimumHeight(180);
  auto *listHost = new QWidget;
  auto *grid = new QGridLayout(listHost);
  grid->setContentsMargins(8, 6, 8, 6);
  grid->setHorizontalSpacing(8);
  grid->setVerticalSpacing(4);

  int r = 0;
  for (const auto &info : allButtons()) {
    auto *nameBox = new QHBoxLayout;
    nameBox->setContentsMargins(0, 0, 0, 0);
    nameBox->setSpacing(6);
    if (info.accentRgb != 0) {
      auto *dot = new QLabel(listHost);
      dot->setFixedSize(10, 10);
      QPixmap pm(10, 10);
      pm.fill(Qt::transparent);
      QPainter qp(&pm);
      qp.setRenderHint(QPainter::Antialiasing, true);
      qp.setBrush(QColor(info.accentRgb));
      qp.setPen(QColor(0, 0, 0, 140));
      qp.drawEllipse(1, 1, 8, 8);
      dot->setPixmap(pm);
      nameBox->addWidget(dot);
    } else {
      auto *spacer = new QWidget(listHost);
      spacer->setFixedSize(10, 10);
      nameBox->addWidget(spacer);
    }
    auto *lbl = label(QString::fromUtf8(info.label), listHost, "small");
    lbl->setFixedWidth(116);
    nameBox->addWidget(lbl);
    grid->addLayout(nameBox, r, 0);

    auto *keyBtn = new PButton("None", listHost);
    keyBtn->setFixedWidth(98);
    auto *clearKeyBtn = new PButton("×", listHost);
    clearKeyBtn->setFixedWidth(26);
    auto *keyRow = new QHBoxLayout;
    keyRow->setContentsMargins(0, 0, 0, 0);
    keyRow->setSpacing(4);
    keyRow->addWidget(keyBtn);
    keyRow->addWidget(clearKeyBtn);
    grid->addLayout(keyRow, r, 1);

    auto *padCombo = new PCombo(listHost);
    padCombo->addItem("None", QString());
    for (const auto &g : allGamepadInputs())
      padCombo->addItem(g.second, gamepadInputJsonKey(g.first));
    grid->addWidget(padCombo, r, 2);

    auto *setPadBtn = new PButton("Set", listHost);
    setPadBtn->setFixedWidth(48);
    grid->addWidget(setPadBtn, r, 3);

    RowWidgets rw{info.button, keyBtn, clearKeyBtn, padCombo, setPadBtn};
    rows.append(rw);

    const Button btn = info.button;
    connect(keyBtn, &PButton::clicked, this, [this, btn] {
      if (capturingKey && capturingKeyButton == btn)
        stopAllCaptures();
      else
        beginKeyCapture(btn);
    });
    connect(clearKeyBtn, &PButton::clicked, this, [this, btn] {
      stopAllCaptures();
      current.clearKeyForButton(btn);
      rebuildUiFromControls();
      emit controlsChanged(current);
    });
    connect(padCombo, qOverload<int>(&QComboBox::currentIndexChanged), this,
            [this, btn, padCombo](int) {
              stopAllCaptures();
              const QString key = padCombo->currentData().toString();
              GamepadInput inp{};
              if (key.isEmpty())
                current.clearGamepadForButton(btn);
              else if (parseGamepadInputJsonKey(key, inp))
                current.setGamepadForButton(btn, inp);
              rebuildUiFromControls();
              emit controlsChanged(current);
            });
    connect(setPadBtn, &PButton::clicked, this, [this, btn] {
      if (capturingPad && capturingPadButton == btn)
        stopAllCaptures();
      else
        beginPadCapture(btn);
    });
    ++r;
  }
  grid->setColumnStretch(2, 1);
  scroll->setWidget(listHost);
  outer->addWidget(scroll, 1);

  auto *bottomRow = new QHBoxLayout;
  bottomRow->setSpacing(8);
  auto *tip = label(
      "Mapped keys send AppleJack buttons; mouse moves trackball; other keys type normally.",
      this, "small", true);
  tip->ink = 0xff555555;
  bottomRow->addWidget(tip, 1);
  auto *resetBtn = button(
      "Reset Defaults",
      [this] {
        stopAllCaptures();
        current = Controls::defaultConfig();
        rebuildUiFromControls();
        emit controlsChanged(current);
      },
      this);
  bottomRow->addWidget(resetBtn);
  outer->addLayout(bottomRow);

  connect(kbdEnableCheck, &PButton::toggled, this, [this](bool on) {
    current.keyboardMappingEnabled = on;
    emit controlsChanged(current);
  });
  connect(padEnableCheck, &PButton::toggled, this, [this](bool on) {
    current.gamepadEnabled = on;
    emit controlsChanged(current);
  });
  connect(stickModeCombo, qOverload<int>(&QComboBox::currentIndexChanged), this,
          [this](int) {
            current.stickMode =
                parseStickModeJsonKey(stickModeCombo->currentData().toString());
            emit controlsChanged(current);
          });
  connect(speedCombo, qOverload<int>(&QComboBox::currentIndexChanged), this,
          [this](int) {
            current.stickSensitivity = speedCombo->currentData().toDouble();
            emit controlsChanged(current);
          });

  connect(&pollTimer, &QTimer::timeout, this, &ControlsWidget::pollGamepad);
  pollTimer.start(33);

  rebuildUiFromControls();
  refreshControllerStatus();
}

ControlsWidget::~ControlsWidget() {
  stopAllCaptures();
  pollTimer.stop();
}

void ControlsWidget::setControls(const Controls &next) {
  stopAllCaptures();
  current = next;
  rebuildUiFromControls();
}

void ControlsWidget::rebuildUiFromControls() {
  {
    QSignalBlocker b1(kbdEnableCheck);
    QSignalBlocker b2(padEnableCheck);
    QSignalBlocker b3(stickModeCombo);
    QSignalBlocker b4(speedCombo);
    kbdEnableCheck->setChecked(current.keyboardMappingEnabled);
    padEnableCheck->setChecked(current.gamepadEnabled);
    const int smIdx =
        stickModeCombo->findData(stickModeJsonKey(current.stickMode));
    stickModeCombo->setCurrentIndex(std::max(0, smIdx));

    int bestSpeed = 0;
    double bestDist = 1e9;
    for (int i = 0; i < speedCombo->count(); ++i) {
      const double d =
          std::abs(speedCombo->itemData(i).toDouble() - current.stickSensitivity);
      if (d < bestDist) {
        bestDist = d;
        bestSpeed = i;
      }
    }
    speedCombo->setCurrentIndex(bestSpeed);
  }

  for (const auto &rw : rows) {
    const bool capK = capturingKey && capturingKeyButton == rw.button;
    const bool hasK = current.hasKeyForButton(rw.button);
    rw.keyBtn->setText(
        capK ? QStringLiteral("Press key…")
             : (hasK ? carbonKeyLabel(current.keyForButton(rw.button))
                     : QStringLiteral("None")));
    rw.clearKeyBtn->setEnabled(hasK);

    QSignalBlocker bc(rw.padCombo);
    if (current.hasGamepadForButton(rw.button)) {
      const int idx = rw.padCombo->findData(
          gamepadInputJsonKey(current.gamepadForButton(rw.button)));
      rw.padCombo->setCurrentIndex(std::max(0, idx));
    } else {
      rw.padCombo->setCurrentIndex(0);
    }

    const bool capP = capturingPad && capturingPadButton == rw.button;
    rw.setPadBtn->setText(capP ? QStringLiteral("Press…") : QStringLiteral("Set"));
  }
}

void ControlsWidget::refreshControllerStatus() {
  const QStringList names = poller.connectedNames();
  const bool anyConnected = !names.isEmpty();
  controllerLabel->setText(
      anyConnected
          ? names.join(", ")
          : QStringLiteral("No game controller detected (connect via USB or Bluetooth)"));
  for (const auto &rw : rows)
    rw.setPadBtn->setVisible(anyConnected);
}

void ControlsWidget::stopAllCaptures() {
  if (capturingKey) {
    capturingKey = false;
    qApp->removeEventFilter(this);
  }
  capturingPad = false;
  padCaptureBaseline.clear();
  rebuildUiFromControls();
}

void ControlsWidget::beginKeyCapture(Button b) {
  stopAllCaptures();
  capturingKey = true;
  capturingKeyButton = b;
  qApp->installEventFilter(this);
  rebuildUiFromControls();
}

void ControlsWidget::beginPadCapture(Button b) {
  stopAllCaptures();
  capturingPad = true;
  capturingPadButton = b;
  padCaptureBaseline = poller.poll(current).pressedInputs;
  rebuildUiFromControls();
}

bool ControlsWidget::eventFilter(QObject *obj, QEvent *event) {
  Q_UNUSED(obj);
  if (capturingKey && event->type() == QEvent::KeyPress) {
    auto *ke = static_cast<QKeyEvent *>(event);
    if (ke->key() == Qt::Key_Escape) {
      stopAllCaptures();
      return true;
    }
    const quint16 carbon = qtKeyToCarbon(ke->key());
    if (carbon != 0xFFFFu) {
      current.setKeyForButton(capturingKeyButton, carbon);
      stopAllCaptures();
      emit controlsChanged(current);
      return true;
    }
    return true;
  }
  return QWidget::eventFilter(obj, event);
}

void ControlsWidget::pollGamepad() {
  static int counter = 0;
  if (++counter % 30 == 0)
    refreshControllerStatus();

  if (!capturingPad)
    return;
  const auto res = poller.poll(current);
  padCaptureBaseline.intersect(res.pressedInputs);
  const auto fresh = res.pressedInputs - padCaptureBaseline;
  if (!fresh.isEmpty()) {
    const GamepadInput chosen = *fresh.constBegin();
    const Button target = capturingPadButton;
    capturingPad = false;
    padCaptureBaseline.clear();
    current.setGamepadForButton(target, chosen);
    rebuildUiFromControls();
    emit controlsChanged(current);
  }
}

} // namespace Pippin
