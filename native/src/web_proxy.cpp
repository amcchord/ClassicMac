#include "web_proxy.h"
#include <QBuffer>
#include <QCoreApplication>
#include <QHostInfo>
#include <QImage>
#include <QImageReader>
#include <QLibrary>
#include <QNetworkProxy>
#include <QPointer>
#include <QRegularExpression>
#include <QStringDecoder>
#ifndef QT_NO_SSL
#include <QSslSocket>
#endif
#include <QTcpSocket>
#include <QTimer>
#include <QUrl>
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <zlib.h>

namespace WebProxy {

namespace {

constexpr qint64 kMaxRequestHeaderBytes = 64 * 1024;
constexpr qint64 kMaxRequestBodyBytes = 16 * 1024 * 1024;
constexpr qint64 kMaxResponseBytes = 32 * 1024 * 1024;
constexpr int kMaxConcurrentSessions = 64;
constexpr int kMaxImageDimension = 8192;
constexpr qint64 kMaxImagePixels = 33554432LL; // 32M pixels
constexpr int kUpstreamTimeoutMs = 20000;

bool hasCrlfOrNul(const QByteArray &b) {
  for (char ch : b) {
    if (ch == '\r' || ch == '\n' || ch == '\0')
      return true;
  }
  return false;
}

bool isValidHeaderName(const QByteArray &name) {
  if (name.isEmpty())
    return false;
  for (unsigned char c : name) {
    if (c <= 0x20 || c >= 0x7f || c == ':')
      return false;
  }
  return true;
}

QByteArray sanitizeWireLine(QByteArray b) {
  b.replace('\r', ' ');
  b.replace('\n', ' ');
  b.replace('\0', ' ');
  return b;
}

bool decodeTextUtf8OrLatin1(const QByteArray &data, QString &outText,
                            bool &wasUtf8) {
  QStringDecoder dec(QStringDecoder::Utf8);
  QString decoded = dec.decode(data);
  if (!dec.hasError()) {
    outText = std::move(decoded);
    wasUtf8 = true;
    return true;
  }
  outText = QString::fromLatin1(data);
  wasUtf8 = false;
  return true;
}

QByteArray encodeTextMatching(const QString &text, bool asUtf8) {
  return asUtf8 ? text.toUtf8() : text.toLatin1();
}

bool isBlockedIPv4(quint32 ip) {
  const quint8 a = quint8((ip >> 24) & 0xffu);
  const quint8 b = quint8((ip >> 16) & 0xffu);
  const quint8 c = quint8((ip >> 8) & 0xffu);
  if (a == 0) // 0.0.0.0/8 ("this network")
    return true;
  if (a == 10) // 10.0.0.0/8 (RFC1918)
    return true;
  if (a == 100 && (b >= 64 && b <= 127)) // 100.64.0.0/10 (CGNAT)
    return true;
  if (a == 127) // 127.0.0.0/8 (loopback)
    return true;
  if (a == 169 && b == 254) // 169.254.0.0/16 (link-local / metadata)
    return true;
  if (a == 172 && (b >= 16 && b <= 31)) // 172.16.0.0/12 (RFC1918)
    return true;
  if (a == 192 && b == 0 && (c == 0 || c == 2)) // 192.0.0.0/24, TEST-NET-1
    return true;
  if (a == 192 && b == 168) // 192.168.0.0/16 (RFC1918)
    return true;
  if (a == 198 && (b == 18 || b == 19)) // 198.18.0.0/15 (benchmark)
    return true;
  if (a == 198 && b == 51 && c == 100) // TEST-NET-2
    return true;
  if (a == 203 && b == 0 && c == 113) // TEST-NET-3
    return true;
  if (a >= 224) // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved/broadcast
    return true;
  return false;
}

bool tryParseObscureIPv4(const QString &host, quint32 &outIp) {
  // Reject non-standard integer / hex / octal IPv4 representations like
  // 2130706433, 0x7f000001, 0177.0.0.1, 127.1 that OS resolvers accept.
  const QStringList parts = host.split('.');
  if (parts.isEmpty() || parts.size() > 4)
    return false;
  quint64 vals[4] = {};
  for (int i = 0; i < parts.size(); ++i) {
    const QString &p = parts[i];
    if (p.isEmpty())
      return false;
    bool ok = false;
    quint64 v = 0;
    if (p.startsWith(QLatin1String("0x"), Qt::CaseInsensitive)) {
      v = p.mid(2).toULongLong(&ok, 16);
    } else if (p.size() > 1 && p.startsWith('0')) {
      v = p.toULongLong(&ok, 8);
    } else {
      v = p.toULongLong(&ok, 10);
    }
    if (!ok)
      return false;
    vals[i] = v;
  }
  if (parts.size() == 1) {
    if (vals[0] > 0xffffffffULL)
      return false;
    outIp = quint32(vals[0]);
    return true;
  }
  if (parts.size() == 2) {
    if (vals[0] > 0xffULL || vals[1] > 0xffffffULL)
      return false;
    outIp = quint32((vals[0] << 24) | vals[1]);
    return true;
  }
  if (parts.size() == 3) {
    if (vals[0] > 0xffULL || vals[1] > 0xffULL || vals[2] > 0xffffULL)
      return false;
    outIp = quint32((vals[0] << 24) | (vals[1] << 16) | vals[2]);
    return true;
  }
  if (vals[0] > 0xffULL || vals[1] > 0xffULL || vals[2] > 0xffULL ||
      vals[3] > 0xffULL)
    return false;
  outIp = quint32((vals[0] << 24) | (vals[1] << 16) | (vals[2] << 8) | vals[3]);
  return true;
}

QString stripBracketsAndZone(QString h) {
  h = h.trimmed();
  if (h.startsWith('[') && h.endsWith(']')) {
    h = h.mid(1, h.size() - 2);
    const int pct = h.indexOf('%');
    if (pct >= 0)
      h.truncate(pct);
  }
  return h;
}

bool splitHostPort(const QString &authority, QString &outHost,
                   quint16 &outPort, quint16 defaultPort) {
  QString s = authority.trimmed();
  if (s.isEmpty())
    return false;
  outPort = defaultPort;
  if (s.startsWith('[')) {
    const int close = s.indexOf(']');
    if (close < 0)
      return false;
    outHost = s.mid(1, close - 1);
    const QString rest = s.mid(close + 1);
    if (!rest.isEmpty()) {
      if (!rest.startsWith(':'))
        return false;
      bool ok = false;
      const int p = rest.mid(1).toInt(&ok);
      if (!ok || p < 1 || p > 65535)
        return false;
      outPort = quint16(p);
    }
    return !outHost.isEmpty();
  }
  const int colon = s.lastIndexOf(':');
  if (colon >= 0 && s.indexOf(':') == colon) {
    bool ok = false;
    const int p = s.mid(colon + 1).toInt(&ok);
    if (!ok || p < 1 || p > 65535)
      return false;
    outPort = quint16(p);
    outHost = s.left(colon);
  } else {
    outHost = s;
  }
  outHost = outHost.trimmed();
  return !outHost.isEmpty();
}

QByteArray headerValue(const QList<QPair<QByteArray, QByteArray>> &headers,
                       const QByteArray &name) {
  for (const auto &h : headers) {
    if (h.first.compare(name, Qt::CaseInsensitive) == 0)
      return h.second;
  }
  return {};
}

bool isTextRewriteType(const QByteArray &mimeLower,
                       const QByteArray &requestPath,
                       const QByteArray &body) {
  if (mimeLower.startsWith("text/html") ||
      mimeLower.startsWith("application/xhtml") ||
      mimeLower.startsWith("text/css") ||
      mimeLower.startsWith("application/javascript") ||
      mimeLower.startsWith("text/javascript") ||
      mimeLower.startsWith("application/x-javascript") ||
      mimeLower.startsWith("application/json") ||
      mimeLower.startsWith("text/xml") ||
      mimeLower.startsWith("application/xml") ||
      mimeLower.startsWith("application/x-apple-plist") ||
      mimeLower.startsWith("application/rss+xml") ||
      mimeLower.startsWith("application/atom+xml"))
    return true;
  if (mimeLower.startsWith("text/plain") || mimeLower.isEmpty()) {
    const QByteArray lowerPath = requestPath.toLower();
    if (lowerPath.endsWith(".sucatalog") || lowerPath.endsWith(".plist") ||
        lowerPath.endsWith(".dist") || lowerPath.endsWith(".xml") ||
        lowerPath.endsWith(".css") || lowerPath.endsWith(".js"))
      return true;
    const QByteArray head = body.left(256).trimmed();
    if (head.startsWith("<?xml") || head.contains("<!DOCTYPE plist") ||
        head.contains("<plist"))
      return true;
  }
  return false;
}

bool isHtmlMime(const QByteArray &mimeLower) {
  return mimeLower.startsWith("text/html") ||
         mimeLower.startsWith("application/xhtml");
}

bool hasTransparentPixel(const QImage &img) {
  if (!img.hasAlphaChannel())
    return false;
  const QImage argb = img.format() == QImage::Format_ARGB32
                          ? img
                          : img.convertToFormat(QImage::Format_ARGB32);
  for (int y = 0; y < argb.height(); ++y) {
    const auto *row = reinterpret_cast<const QRgb *>(argb.constScanLine(y));
    for (int x = 0; x < argb.width(); ++x) {
      if (qAlpha(row[x]) < 255)
        return true;
    }
  }
  return false;
}

bool isWebPBytes(const QByteArray &data) {
  return data.size() >= 12 && std::memcmp(data.constData(), "RIFF", 4) == 0 &&
         std::memcmp(data.constData() + 8, "WEBP", 4) == 0;
}

bool isAvifBytes(const QByteArray &data) {
  if (data.size() < 12)
    return false;
  if (std::memcmp(data.constData() + 4, "ftyp", 4) != 0)
    return false;
  const QByteArray brand = data.mid(8, 4);
  return brand == "avif" || brand == "avis" || brand == "mif1";
}

QImage decodeWebPViaDynamicLib(const QByteArray &data) {
  using InfoFn = int (*)(const uint8_t *, size_t, int *, int *);
  using DecodeFn = uint8_t *(*)(const uint8_t *, size_t, int *, int *);
  using FreeFn = void (*)(void *);
  static std::once_flag initFlag;
  static InfoFn getInfo = nullptr;
  static DecodeFn decodeRGBA = nullptr;
  static FreeFn webpFree = nullptr;
  std::call_once(initFlag, [] {
    QStringList names;
    const QString appDir = QCoreApplication::instance()
                               ? QCoreApplication::applicationDirPath()
                               : QString();
#ifdef Q_OS_WIN
    if (!appDir.isEmpty()) {
      names << appDir + QStringLiteral("/libwebp-7.dll")
            << appDir + QStringLiteral("/libwebp.dll");
    }
    names << QStringLiteral("libwebp-7") << QStringLiteral("libwebp")
          << QStringLiteral("webp");
#elif defined(Q_OS_MACOS)
    if (!appDir.isEmpty()) {
      names << appDir + QStringLiteral("/../Frameworks/libwebp.7.dylib")
            << appDir + QStringLiteral("/libwebp.7.dylib")
            << appDir + QStringLiteral("/libwebp.dylib");
    }
    names << QStringLiteral("libwebp.7.dylib")
          << QStringLiteral("libwebp.dylib");
#else
    if (!appDir.isEmpty()) {
      names << appDir + QStringLiteral("/lib/libwebp.so.7")
            << appDir + QStringLiteral("/../lib/libwebp.so.7")
            << appDir + QStringLiteral("/libwebp.so.7");
    }
    names << QStringLiteral("libwebp.so.7") << QStringLiteral("libwebp.so.6")
          << QStringLiteral("libwebp");
#endif
    for (const QString &libName : names) {
      auto *lib = new QLibrary(libName);
      if (lib->load()) {
        auto infoSym = reinterpret_cast<InfoFn>(lib->resolve("WebPGetInfo"));
        auto decSym =
            reinterpret_cast<DecodeFn>(lib->resolve("WebPDecodeRGBA"));
        auto freeSym = reinterpret_cast<FreeFn>(lib->resolve("WebPFree"));
        // Require both decode and matching library WebPFree (critical for Win32 CRT safety).
        if (infoSym && decSym && freeSym) {
          getInfo = infoSym;
          decodeRGBA = decSym;
          webpFree = freeSym;
          break;
        }
      }
      delete lib;
    }
  });
  if (!getInfo || !decodeRGBA || !webpFree)
    return {};
  int probeW = 0, probeH = 0;
  if (!getInfo(reinterpret_cast<const uint8_t *>(data.constData()),
               size_t(data.size()), &probeW, &probeH) ||
      probeW <= 0 || probeH <= 0 || probeW > kMaxImageDimension ||
      probeH > kMaxImageDimension ||
      qint64(probeW) * qint64(probeH) > kMaxImagePixels) {
    return {};
  }
  int w = 0, h = 0;
  uint8_t *rgba = decodeRGBA(reinterpret_cast<const uint8_t *>(data.constData()),
                             size_t(data.size()), &w, &h);
  if (!rgba)
    return {};
  if (w <= 0 || h <= 0 || w > kMaxImageDimension || h > kMaxImageDimension ||
      qint64(w) * qint64(h) > kMaxImagePixels) {
    webpFree(rgba);
    return {};
  }
  QImage img(w, h, QImage::Format_RGBA8888);
  for (int y = 0; y < h; ++y) {
    std::memcpy(img.scanLine(y), rgba + size_t(y) * size_t(w) * 4,
                size_t(w) * 4);
  }
  webpFree(rgba);
  return img;
}

HttpResponse makeErrorResponse(int code, const QByteArray &reason,
                               const QByteArray &message) {
  HttpResponse r;
  r.statusCode = code;
  r.reasonPhrase = reason;
  r.headers.emplaceBack("Content-Type", "text/plain; charset=utf-8");
  r.body = message;
  return r;
}

QByteArray rewriteLazyImgTags(const QByteArray &html) {
  QString s;
  bool wasUtf8 = true;
  decodeTextUtf8OrLatin1(html, s, wasUtf8);
  static const QRegularExpression imgTagRe(
      QStringLiteral("<img\\b[^>]*>"),
      QRegularExpression::CaseInsensitiveOption |
          QRegularExpression::DotMatchesEverythingOption);
  static const QRegularExpression dataSrcRe(
      QStringLiteral("\\bdata-(?:lazy-)?src\\s*=\\s*(?:\"([^\"]+)\"|'([^']+)'|([^\\s>]+))"),
      QRegularExpression::CaseInsensitiveOption);
  static const QRegularExpression srcRe(
      QStringLiteral("\\bsrc\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]*))"),
      QRegularExpression::CaseInsensitiveOption);

  QString out;
  out.reserve(s.size() + 64);
  int lastPos = 0;
  auto it = imgTagRe.globalMatch(s);
  while (it.hasNext()) {
    const auto m = it.next();
    out.append(s.mid(lastPos, m.capturedStart() - lastPos));
    lastPos = m.capturedEnd();
    QString tag = m.captured(0);
    const auto dm = dataSrcRe.match(tag);
    if (dm.hasMatch()) {
      QString lazyUrl = !dm.captured(1).isEmpty()   ? dm.captured(1)
                        : !dm.captured(2).isEmpty() ? dm.captured(2)
                                                    : dm.captured(3);
      lazyUrl = lazyUrl.trimmed();
      if (!lazyUrl.isEmpty()) {
        if (lazyUrl.startsWith(QLatin1String("https://"), Qt::CaseInsensitive))
          lazyUrl = QStringLiteral("http://") + lazyUrl.mid(8);
        const auto sm = srcRe.match(tag);
        if (!sm.hasMatch()) {
          // Insert src right after <img
          tag.insert(4, QStringLiteral(" src=\"") + lazyUrl + QLatin1Char('"'));
        } else {
          const QString curSrc = (!sm.captured(1).isEmpty()   ? sm.captured(1)
                                  : !sm.captured(2).isEmpty() ? sm.captured(2)
                                                              : sm.captured(3))
                                     .trimmed();
          const bool isPlaceholder =
              curSrc.isEmpty() ||
              curSrc.startsWith(QLatin1String("data:"), Qt::CaseInsensitive) ||
              curSrc.compare(QLatin1String("about:blank"),
                             Qt::CaseInsensitive) == 0;
          if (isPlaceholder) {
            tag.replace(sm.capturedStart(), sm.capturedLength(),
                        QStringLiteral("src=\"") + lazyUrl + QLatin1Char('"'));
          }
        }
      }
    }
    out.append(tag);
  }
  out.append(s.mid(lastPos));
  return encodeTextMatching(out, wasUtf8);
}

bool parseUpstreamRawResponse(const QByteArray &raw, bool isHeadRequest,
                              HttpResponse &outResp,
                              bool *decompressErrorOut = nullptr) {
  if (decompressErrorOut)
    *decompressErrorOut = false;
  int headerEnd = raw.indexOf("\r\n\r\n");
  int sepLen = 4;
  if (headerEnd < 0) {
    headerEnd = raw.indexOf("\n\n");
    sepLen = 2;
  }
  if (headerEnd < 0)
    return false;
  const QByteArray headerBlock = raw.left(headerEnd);
  QByteArray body = raw.mid(headerEnd + sepLen);
  const QList<QByteArray> lines = headerBlock.split('\n');
  if (lines.isEmpty())
    return false;
  QByteArray statusLine = lines[0];
  if (statusLine.endsWith('\r'))
    statusLine.chop(1);
  if (hasCrlfOrNul(statusLine))
    return false;
  // HTTP/1.x <code> <reason>
  const int sp1 = statusLine.indexOf(' ');
  if (sp1 < 0 || !statusLine.startsWith("HTTP/"))
    return false;
  int sp2 = statusLine.indexOf(' ', sp1 + 1);
  const QByteArray codeBytes =
      sp2 > 0 ? statusLine.mid(sp1 + 1, sp2 - sp1 - 1) : statusLine.mid(sp1 + 1);
  bool ok = false;
  const int code = codeBytes.toInt(&ok);
  if (!ok || code < 100 || code > 599)
    return false;
  outResp = HttpResponse{};
  outResp.statusCode = code;
  outResp.reasonPhrase =
      sp2 > 0 ? sanitizeWireLine(statusLine.mid(sp2 + 1).trimmed())
              : QByteArray("OK");
  for (int i = 1; i < lines.size(); ++i) {
    QByteArray line = lines[i];
    if (line.endsWith('\r'))
      line.chop(1);
    if (line.isEmpty())
      continue;
    if (hasCrlfOrNul(line))
      return false;
    const int colon = line.indexOf(':');
    if (colon <= 0)
      continue;
    const QByteArray name = line.left(colon).trimmed();
    const QByteArray val = line.mid(colon + 1).trimmed();
    if (!isValidHeaderName(name))
      continue;
    outResp.headers.emplaceBack(name, val);
  }
  if (isHeadRequest || code == 204 || code == 304 || (code >= 100 && code < 200)) {
    outResp.body.clear();
    return true;
  }
  const QByteArray te =
      headerValue(outResp.headers, "Transfer-Encoding").toLower();
  if (te.contains("chunked")) {
    QByteArray decoded;
    if (!decodeChunkedBody(body, decoded, kMaxResponseBytes)) {
      if (decompressErrorOut)
        *decompressErrorOut = true;
      return false;
    }
    body = decoded;
  }
  const QByteArray ce =
      headerValue(outResp.headers, "Content-Encoding").toLower();
  if (!ce.isEmpty() && ce != "identity") {
    QByteArray decompressed;
    if (!decompressBody(body, ce, decompressed, kMaxResponseBytes)) {
      if (decompressErrorOut)
        *decompressErrorOut = true;
      return false;
    }
    body = decompressed;
  }
  outResp.body = body;
  return true;
}

class ProxySession : public QObject {
public:
  ProxySession(QTcpSocket *clientSock, bool allowLoopback, bool disableHttps,
               int *activeCounter, QObject *parent)
      : QObject(parent), client(clientSock), allowLoopbackForTest(allowLoopback),
        disableHttpsUpgradeForTest(disableHttps), sessionCounter(activeCounter) {
    if (sessionCounter)
      ++(*sessionCounter);
    client->setParent(this);
    timeoutTimer.setSingleShot(true);
    connect(&timeoutTimer, &QTimer::timeout, this, [this] {
      sendAndClose(makeErrorResponse(504, "Gateway Timeout",
                                     "Upstream request timed out.\n"));
    });
    timeoutTimer.start(kUpstreamTimeoutMs);
    connect(client, &QTcpSocket::readyRead, this, &ProxySession::onClientRead);
    connect(client, &QTcpSocket::disconnected, this, [this] {
      if (!finished) {
        finished = true;
        deleteLater();
      }
    });
    if (client->bytesAvailable() > 0)
      onClientRead();
  }
  ~ProxySession() override {
    timeoutTimer.stop();
    if (upstream) {
      upstream->disconnect(this);
      if (upstream->state() != QAbstractSocket::UnconnectedState)
        upstream->abort();
    }
    if (client) {
      client->disconnect(this);
      if (client->state() != QAbstractSocket::UnconnectedState)
        client->abort();
    }
    if (sessionCounter && *sessionCounter > 0)
      --(*sessionCounter);
  }

private:
  QTcpSocket *client = nullptr;
  QByteArray clientBuf;
  bool allowLoopbackForTest = false;
  bool disableHttpsUpgradeForTest = false;
  int *sessionCounter = nullptr;
  bool requestDispatched = false;
  bool finished = false;
  bool fallbackAttempted = false;
  bool usingHttps = false;
  ParsedRequest req;
  QString targetIp;
  quint16 effectiveHttpPort = 80;
  QTcpSocket *upstream = nullptr;
  QByteArray upstreamBuf;
  QTimer timeoutTimer;

  void sendAndClose(const HttpResponse &resp) {
    if (finished)
      return;
    finished = true;
    timeoutTimer.stop();
    if (upstream) {
      upstream->disconnect(this);
      upstream->abort();
      upstream->deleteLater();
      upstream = nullptr;
    }
    if (client && client->state() == QAbstractSocket::ConnectedState) {
      const QByteArray wire = serializeHttpResponse(
          resp, req.httpVersion.isEmpty() ? QByteArray("HTTP/1.1") : req.httpVersion,
          req.method.compare("HEAD", Qt::CaseInsensitive) == 0);
      client->write(wire);
      client->flush();
      client->disconnectFromHost();
      if (client->state() != QAbstractSocket::UnconnectedState) {
        connect(client, &QTcpSocket::disconnected, this, &QObject::deleteLater);
        QTimer::singleShot(2000, this, &QObject::deleteLater);
        return;
      }
    }
    deleteLater();
  }

  void onClientRead() {
    if (requestDispatched || finished)
      return;
    clientBuf.append(client->readAll());
    int headerEnd = clientBuf.indexOf("\r\n\r\n");
    int sepLen = 4;
    if (headerEnd < 0) {
      headerEnd = clientBuf.indexOf("\n\n");
      sepLen = 2;
    }
    if (headerEnd < 0) {
      if (clientBuf.size() > kMaxRequestHeaderBytes) {
        sendAndClose(makeErrorResponse(431, "Request Header Fields Too Large",
                                       "Request headers too large.\n"));
      }
      return;
    }
    const QByteArray rawHeaders = clientBuf.left(headerEnd);
    const QByteArray bodyPart = clientBuf.mid(headerEnd + sepLen);
    ParsedRequest parsed = parseHttpRequest(rawHeaders, bodyPart);
    if (!parsed.valid) {
      sendAndClose(makeErrorResponse(400, "Bad Request",
                                     "Malformed HTTP request.\n"));
      return;
    }
    if (parsed.isConnect) {
      sendAndClose(makeErrorResponse(
          405, "Method Not Allowed",
          "CONNECT tunneling is not supported by ClassicMac Retro Web Proxy.\n"));
      return;
    }
    const QByteArray clVal = headerValue(parsed.headers, "Content-Length");
    if (!clVal.isEmpty()) {
      bool ok = false;
      const qint64 contentLen = clVal.toLongLong(&ok);
      if (!ok || contentLen < 0 || contentLen > kMaxRequestBodyBytes) {
        sendAndClose(makeErrorResponse(413, "Payload Too Large",
                                       "Request body too large.\n"));
        return;
      }
      if (bodyPart.size() < contentLen)
        return; // wait for rest of body
      parsed.body = bodyPart.left(int(contentLen));
    }
    requestDispatched = true;
    req = parsed;
    beginResolve();
  }

  void beginResolve() {
    if (!allowLoopbackForTest && isBlockedHostLiteral(req.host)) {
      sendAndClose(makeErrorResponse(
          403, "Forbidden",
          "Blocked by ClassicMac Retro Web Proxy SSRF policy.\n"));
      return;
    }
    QHostAddress literal(stripBracketsAndZone(req.host));
    if (!literal.isNull()) {
      if (!allowLoopbackForTest && isBlockedAddress(literal)) {
        sendAndClose(makeErrorResponse(
            403, "Forbidden",
            "Blocked private or loopback destination address.\n"));
        return;
      }
      startUpstreamConnect(literal.toString());
      return;
    }
    QPointer<ProxySession> self(this);
    QHostInfo::lookupHost(req.host, this, [self](const QHostInfo &info) {
      if (!self || self->finished)
        return;
      if (info.error() != QHostInfo::NoError || info.addresses().isEmpty()) {
        self->sendAndClose(makeErrorResponse(
            502, "Bad Gateway",
            "Could not resolve destination host.\n"));
        return;
      }
      QHostAddress chosen;
      for (const QHostAddress &addr : info.addresses()) {
        if (!self->allowLoopbackForTest && isBlockedAddress(addr)) {
          self->sendAndClose(makeErrorResponse(
              403, "Forbidden",
              "Destination resolved to a blocked private or loopback address.\n"));
          return;
        }
        if (chosen.isNull() ||
            (chosen.protocol() != QAbstractSocket::IPv4Protocol &&
             addr.protocol() == QAbstractSocket::IPv4Protocol)) {
          chosen = addr;
        }
      }
      if (chosen.isNull()) {
        self->sendAndClose(makeErrorResponse(502, "Bad Gateway",
                                             "No usable destination address.\n"));
        return;
      }
      self->startUpstreamConnect(chosen.toString());
    });
  }

  void startUpstreamConnect(const QString &ip) {
    targetIp = ip;
    effectiveHttpPort = req.port;
#ifndef QT_NO_SSL
    const bool sslAvailable = QSslSocket::supportsSsl();
#else
    const bool sslAvailable = false;
#endif
    const bool tryHttpsFirst =
        !disableHttpsUpgradeForTest && sslAvailable &&
        (req.port == 80 || req.port == 443);
    connectUpstream(tryHttpsFirst);
  }

  QByteArray buildUpstreamRequest() const {
    QByteArray out;
    out.append(sanitizeWireLine(req.method));
    out.append(' ');
    out.append(req.targetPath.isEmpty() ? QByteArray("/")
                                        : sanitizeWireLine(req.targetPath));
    out.append(" HTTP/1.1\r\n");

    QByteArray hostHdr = sanitizeWireLine(req.host.toUtf8());
    if (hostHdr.contains(':') && !hostHdr.startsWith('['))
      hostHdr = '[' + hostHdr + ']';
    const quint16 activePort = usingHttps ? (req.port == 80 ? 443 : req.port)
                                          : effectiveHttpPort;
    if ((usingHttps && activePort != 443) || (!usingHttps && activePort != 80)) {
      hostHdr.append(':');
      hostHdr.append(QByteArray::number(activePort));
    }
    out.append("Host: ");
    out.append(hostHdr);
    out.append("\r\n");

    bool hasUserAgent = false;
    for (const auto &h : req.headers) {
      const QByteArray k = h.first.toLower();
      if (k == "host" || k == "connection" || k == "proxy-connection" ||
          k == "keep-alive" || k == "proxy-authorization" ||
          k == "proxy-authenticate" || k == "te" || k == "trailer" ||
          k == "transfer-encoding" || k == "upgrade" ||
          k == "accept-encoding" || k == "content-length")
        continue;
      if (!isValidHeaderName(h.first) || hasCrlfOrNul(h.second))
        continue;
      if (k == "user-agent")
        hasUserAgent = true;
      out.append(h.first);
      out.append(": ");
      out.append(h.second);
      out.append("\r\n");
    }
    if (!hasUserAgent)
      out.append("User-Agent: Mozilla/4.0 (compatible; ClassicMac RetroWebProxy)\r\n");
    out.append("Accept-Encoding: gzip, deflate\r\n");
    out.append("Connection: close\r\n");
    if (!req.body.isEmpty()) {
      out.append("Content-Length: ");
      out.append(QByteArray::number(req.body.size()));
      out.append("\r\n");
    }
    out.append("\r\n");
    out.append(req.body);
    return out;
  }

  void connectUpstream(bool useHttps) {
    if (upstream) {
      upstream->disconnect(this);
      upstream->abort();
      upstream->deleteLater();
      upstream = nullptr;
    }
    upstreamBuf.clear();
    usingHttps = useHttps;
    const quint16 dialPort =
        useHttps ? (req.port == 80 ? 443 : req.port) : effectiveHttpPort;

    auto handleFailure = [this]() {
      if (finished)
        return;
      if (usingHttps && !fallbackAttempted && req.port != 443) {
        fallbackAttempted = true;
        connectUpstream(false);
        return;
      }
      sendAndClose(makeErrorResponse(502, "Bad Gateway",
                                     "Could not connect to upstream server.\n"));
    };

    if (useHttps) {
#ifndef QT_NO_SSL
      auto *ssl = new QSslSocket(this);
      ssl->setProxy(QNetworkProxy::NoProxy);
      upstream = ssl;
      connect(ssl, &QSslSocket::encrypted, this, [this, ssl] {
        if (!finished) {
          ssl->write(buildUpstreamRequest());
          ssl->flush();
        }
      });
      connect(ssl, &QSslSocket::sslErrors, this,
              [handleFailure](const QList<QSslError> &) { handleFailure(); });
      connect(ssl, &QAbstractSocket::errorOccurred, this,
              [this, handleFailure](QAbstractSocket::SocketError err) {
                if (err == QAbstractSocket::RemoteHostClosedError) {
                  // On Windows Winsock, RemoteHostClosedError can fire before
                  // readyRead drains the receive buffer; let disconnected ->
                  // onUpstreamFinished() drain remaining bytes and decide
                  // valid response vs empty-response fallback / 502.
                  if (upstream)
                    upstreamBuf.append(upstream->readAll());
                  return;
                }
                handleFailure();
              });
      connect(ssl, &QIODevice::readyRead, this, &ProxySession::onUpstreamRead);
      connect(ssl, &QAbstractSocket::disconnected, this,
              &ProxySession::onUpstreamFinished);
      ssl->connectToHostEncrypted(targetIp, dialPort, req.host);
#else
      handleFailure();
#endif
    } else {
      auto *tcp = new QTcpSocket(this);
      tcp->setProxy(QNetworkProxy::NoProxy);
      upstream = tcp;
      connect(tcp, &QTcpSocket::connected, this, [this, tcp] {
        if (!finished) {
          tcp->write(buildUpstreamRequest());
          tcp->flush();
        }
      });
      connect(tcp, &QAbstractSocket::errorOccurred, this,
              [this, handleFailure](QAbstractSocket::SocketError err) {
                if (err == QAbstractSocket::RemoteHostClosedError) {
                  if (upstream)
                    upstreamBuf.append(upstream->readAll());
                  return;
                }
                handleFailure();
              });
      connect(tcp, &QIODevice::readyRead, this, &ProxySession::onUpstreamRead);
      connect(tcp, &QAbstractSocket::disconnected, this,
              &ProxySession::onUpstreamFinished);
      tcp->connectToHost(targetIp, dialPort);
    }
  }

  void onUpstreamRead() {
    if (finished || !upstream)
      return;
    upstreamBuf.append(upstream->readAll());
    if (upstreamBuf.size() > kMaxResponseBytes) {
      sendAndClose(makeErrorResponse(502, "Bad Gateway",
                                     "Upstream response exceeded 32 MB limit.\n"));
      return;
    }
    int headerEnd = upstreamBuf.indexOf("\r\n\r\n");
    int sepLen = 4;
    if (headerEnd < 0) {
      headerEnd = upstreamBuf.indexOf("\n\n");
      sepLen = 2;
    }
    if (headerEnd >= 0) {
      const QByteArray hdrs = upstreamBuf.left(headerEnd);
      const bool isHead = req.method.compare("HEAD", Qt::CaseInsensitive) == 0;
      if (isHead) {
        onUpstreamFinished();
        return;
      }
      const QByteArray lowerHdrs = hdrs.toLower();
      if (!lowerHdrs.contains("transfer-encoding:")) {
        static const QRegularExpression clRe(
            QStringLiteral("(?:^|\\r?\\n)content-length\\s*:\\s*([0-9]+)"),
            QRegularExpression::CaseInsensitiveOption);
        const auto m = clRe.match(QString::fromLatin1(hdrs));
        if (m.hasMatch()) {
          bool ok = false;
          const qint64 cl = m.captured(1).toLongLong(&ok);
          if (ok && cl > kMaxResponseBytes) {
            sendAndClose(makeErrorResponse(
                502, "Bad Gateway",
                "Upstream response exceeded 32 MB limit.\n"));
            return;
          }
          if (ok && cl >= 0 && cl <= kMaxResponseBytes) {
            const qint64 needed = qint64(headerEnd) + qint64(sepLen) + cl;
            if (needed <= kMaxResponseBytes && upstreamBuf.size() >= needed) {
              upstreamBuf.truncate(int(needed));
              onUpstreamFinished();
              return;
            }
          }
        }
      }
    }
  }

  void onUpstreamFinished() {
    if (finished)
      return;
    if (upstream)
      upstreamBuf.append(upstream->readAll());
    if (upstreamBuf.size() > kMaxResponseBytes) {
      sendAndClose(makeErrorResponse(502, "Bad Gateway",
                                     "Upstream response exceeded 32 MB limit.\n"));
      return;
    }
    if (upstreamBuf.isEmpty()) {
      if (usingHttps && !fallbackAttempted && req.port != 443) {
        fallbackAttempted = true;
        connectUpstream(false);
        return;
      }
      sendAndClose(makeErrorResponse(502, "Bad Gateway",
                                     "Empty response from upstream server.\n"));
      return;
    }
    const bool isHead = req.method.compare("HEAD", Qt::CaseInsensitive) == 0;
    HttpResponse parsed;
    bool decompressFailed = false;
    if (!parseUpstreamRawResponse(upstreamBuf, isHead, parsed,
                                  &decompressFailed)) {
      if (!decompressFailed && usingHttps && !fallbackAttempted &&
          req.port != 443) {
        fallbackAttempted = true;
        connectUpstream(false);
        return;
      }
      sendAndClose(makeErrorResponse(
          502, "Bad Gateway",
          decompressFailed ? "Failed to decode upstream HTTP response body.\n"
                           : "Malformed upstream HTTP response.\n"));
      return;
    }
    const HttpResponse downgraded =
        downgradeResponse(parsed, req.targetPath, isHead);
    sendAndClose(downgraded);
  }
};

} // namespace

bool isBlockedAddress(const QHostAddress &addr) {
  if (addr.isNull())
    return true;
  if (addr.isLoopback() || addr.isLinkLocal() || addr.isMulticast() ||
      addr.isBroadcast())
    return true;
  if (addr.protocol() == QAbstractSocket::IPv4Protocol) {
    bool ok = false;
    const quint32 ip = addr.toIPv4Address(&ok);
    return !ok || isBlockedIPv4(ip);
  }
  if (addr.protocol() == QAbstractSocket::IPv6Protocol) {
    const Q_IPV6ADDR v6 = addr.toIPv6Address();
    bool allZero = true;
    for (int i = 0; i < 16; ++i) {
      if (v6[i] != 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) // :: unspecified
      return true;
    // ::1 loopback
    bool first15Zero = true;
    for (int i = 0; i < 15; ++i) {
      if (v6[i] != 0) {
        first15Zero = false;
        break;
      }
    }
    if (first15Zero && v6[15] == 1)
      return true;
    // IPv4-mapped ::ffff:0:0/96
    bool isMapped = true;
    for (int i = 0; i < 10; ++i)
      if (v6[i] != 0)
        isMapped = false;
    if (isMapped && v6[10] == 0xff && v6[11] == 0xff) {
      const quint32 ip4 = (quint32(v6[12]) << 24) | (quint32(v6[13]) << 16) |
                          (quint32(v6[14]) << 8) | quint32(v6[15]);
      return isBlockedIPv4(ip4);
    }
    // IPv4-compatible ::/96
    bool isCompat = true;
    for (int i = 0; i < 12; ++i)
      if (v6[i] != 0)
        isCompat = false;
    if (isCompat) {
      const quint32 ip4 = (quint32(v6[12]) << 24) | (quint32(v6[13]) << 16) |
                          (quint32(v6[14]) << 8) | quint32(v6[15]);
      return isBlockedIPv4(ip4);
    }
    // NAT64 well-known prefix 64:ff9b::/96
    if (v6[0] == 0x00 && v6[1] == 0x64 && v6[2] == 0xff && v6[3] == 0x9b &&
        v6[4] == 0 && v6[5] == 0 && v6[6] == 0 && v6[7] == 0 && v6[8] == 0 &&
        v6[9] == 0 && v6[10] == 0 && v6[11] == 0) {
      const quint32 ip4 = (quint32(v6[12]) << 24) | (quint32(v6[13]) << 16) |
                          (quint32(v6[14]) << 8) | quint32(v6[15]);
      return isBlockedIPv4(ip4);
    }
    // Unique local fc00::/7
    if ((v6[0] & 0xfe) == 0xfc)
      return true;
    // Link-local fe80::/10 and deprecated site-local fec0::/10
    if (v6[0] == 0xfe && (v6[1] & 0x80) == 0x80)
      return true;
    // Multicast ff00::/8
    if (v6[0] == 0xff)
      return true;
    // Documentation 2001:db8::/32
    if (v6[0] == 0x20 && v6[1] == 0x01 && v6[2] == 0x0d && v6[3] == 0xb8)
      return true;
    // Discard 100::/64
    if (v6[0] == 0x01 && v6[1] == 0x00 && v6[2] == 0 && v6[3] == 0 &&
        v6[4] == 0 && v6[5] == 0 && v6[6] == 0 && v6[7] == 0)
      return true;
    return false;
  }
  return true;
}

bool isBlockedHostLiteral(const QString &rawHost) {
  const QString trimmed = rawHost.trimmed();
  if (trimmed.contains('%') && !(trimmed.startsWith('[') && trimmed.endsWith(']')))
    return true;
  QString h = stripBracketsAndZone(trimmed).toLower();
  if (h.isEmpty() || h.size() > 255)
    return true;
  for (QChar ch : h) {
    if (ch.unicode() <= 0x20 || ch.unicode() >= 0x7f)
      return true;
  }
  while (h.endsWith('.'))
    h.chop(1);
  if (h.isEmpty())
    return true;
  if (h == QLatin1String("localhost") ||
      h.endsWith(QLatin1String(".localhost")) ||
      h == QLatin1String("local") ||
      h.endsWith(QLatin1String(".local")) ||
      h.endsWith(QLatin1String(".localdomain")) ||
      h.endsWith(QLatin1String(".internal")) ||
      h.endsWith(QLatin1String(".home.arpa")))
    return true;
  QHostAddress addr(h);
  if (!addr.isNull())
    return isBlockedAddress(addr);
  quint32 obscure = 0;
  if (tryParseObscureIPv4(h, obscure))
    return isBlockedIPv4(obscure);
  return false;
}

ParsedRequest parseHttpRequest(const QByteArray &rawHeaders,
                               const QByteArray &body) {
  ParsedRequest req;
  const QList<QByteArray> lines = rawHeaders.split('\n');
  if (lines.isEmpty())
    return req;
  QByteArray reqLine = lines[0];
  if (reqLine.endsWith('\r'))
    reqLine.chop(1);
  if (hasCrlfOrNul(reqLine))
    return req;
  const QList<QByteArray> parts = reqLine.split(' ');
  if (parts.size() < 2 || parts.size() > 3)
    return req;
  req.method = parts[0].trimmed().toUpper();
  const QByteArray target = parts[1].trimmed();
  req.httpVersion =
      parts.size() >= 3 ? parts[2].trimmed() : QByteArray("HTTP/1.0");
  if (req.method.isEmpty() || target.isEmpty() ||
      !req.httpVersion.startsWith("HTTP/") ||
      !isValidHeaderName(req.method) || hasCrlfOrNul(target) ||
      hasCrlfOrNul(req.httpVersion))
    return req;
  for (int i = 1; i < lines.size(); ++i) {
    QByteArray line = lines[i];
    if (line.endsWith('\r'))
      line.chop(1);
    if (line.isEmpty())
      continue;
    if (hasCrlfOrNul(line))
      return ParsedRequest{};
    const int colon = line.indexOf(':');
    if (colon <= 0)
      return ParsedRequest{};
    const QByteArray hName = line.left(colon).trimmed();
    const QByteArray hVal = line.mid(colon + 1).trimmed();
    if (!isValidHeaderName(hName))
      return ParsedRequest{};
    req.headers.emplaceBack(hName, hVal);
  }
  req.body = body;
  if (req.method == "CONNECT") {
    req.isConnect = true;
    if (!splitHostPort(QString::fromUtf8(target), req.host, req.port, 443) ||
        req.port == 0)
      return ParsedRequest{};
    req.valid = true;
    return req;
  }
  if (target.startsWith("http://") || target.startsWith("HTTP://") ||
      target.startsWith("https://") || target.startsWith("HTTPS://")) {
    const bool isHttps = target.toLower().startsWith("https://");
    const QUrl url(QString::fromUtf8(target));
    if (!url.isValid() || url.host().isEmpty())
      return ParsedRequest{};
    const int parsedPort = url.port(isHttps ? 443 : 80);
    if (parsedPort < 1 || parsedPort > 65535)
      return ParsedRequest{};
    req.host = url.host();
    if (req.host.contains('%') && !req.host.contains(':'))
      return ParsedRequest{};
    req.port = quint16(parsedPort);
    QByteArray path = url.path(QUrl::FullyEncoded).toUtf8();
    if (path.isEmpty())
      path = "/";
    if (url.hasQuery()) {
      path.append('?');
      path.append(url.query(QUrl::FullyEncoded).toUtf8());
    }
    if (hasCrlfOrNul(path))
      return ParsedRequest{};
    req.targetPath = path;
    req.valid = true;
    return req;
  }
  // Transparent origin-form request: GET /path HTTP/1.1 + Host: host[:port]
  if (!target.startsWith('/'))
    return ParsedRequest{};
  const QByteArray hostHdr = headerValue(req.headers, "Host");
  if (hostHdr.isEmpty() || hasCrlfOrNul(hostHdr))
    return ParsedRequest{};
  if (!splitHostPort(QString::fromUtf8(hostHdr), req.host, req.port, 80) ||
      req.port == 0)
    return ParsedRequest{};
  if (req.host.contains('%') && !req.host.contains(':'))
    return ParsedRequest{};
  req.targetPath = target;
  req.valid = true;
  return req;
}

bool decodeChunkedBody(const QByteArray &chunked, QByteArray &out,
                       qint64 maxBytes) {
  out.clear();
  int pos = 0;
  const int len = chunked.size();
  while (pos < len) {
    int lineEnd = chunked.indexOf("\r\n", pos);
    int sepLen = 2;
    if (lineEnd < 0) {
      lineEnd = chunked.indexOf('\n', pos);
      sepLen = 1;
    }
    if (lineEnd < 0)
      return false;
    QByteArray sizeStr = chunked.mid(pos, lineEnd - pos).trimmed();
    const int semi = sizeStr.indexOf(';');
    if (semi >= 0)
      sizeStr.truncate(semi);
    bool ok = false;
    const qint64 chunkSize = sizeStr.trimmed().toLongLong(&ok, 16);
    if (!ok || chunkSize < 0)
      return false;
    pos = lineEnd + sepLen;
    if (chunkSize == 0)
      return true;
    if (pos + chunkSize > len || out.size() + chunkSize > maxBytes)
      return false;
    out.append(chunked.constData() + pos, int(chunkSize));
    pos += int(chunkSize);
    if (pos + 2 <= len && chunked[pos] == '\r' && chunked[pos + 1] == '\n')
      pos += 2;
    else if (pos < len && chunked[pos] == '\n')
      pos += 1;
    else
      return false;
  }
  return true;
}

bool decompressBody(const QByteArray &compressed, const QByteArray &encoding,
                    QByteArray &out, qint64 maxBytes) {
  out.clear();
  if (compressed.isEmpty())
    return true;
  const QByteArray enc = encoding.trimmed().toLower();
  auto runInflate = [&](int windowBits) -> bool {
    z_stream zs{};
    if (inflateInit2(&zs, windowBits) != Z_OK)
      return false;
    zs.next_in =
        reinterpret_cast<Bytef *>(const_cast<char *>(compressed.constData()));
    zs.avail_in = static_cast<uInt>(compressed.size());
    QByteArray result;
    char buf[32768];
    int ret = Z_OK;
    while (ret == Z_OK) {
      zs.next_out = reinterpret_cast<Bytef *>(buf);
      zs.avail_out = sizeof(buf);
      ret = inflate(&zs, Z_NO_FLUSH);
      const int produced = int(sizeof(buf) - zs.avail_out);
      if (produced > 0) {
        if (result.size() + produced > maxBytes) {
          inflateEnd(&zs);
          return false;
        }
        result.append(buf, produced);
      }
    }
    inflateEnd(&zs);
    if (ret != Z_STREAM_END)
      return false;
    out = result;
    return true;
  };
  if (enc.contains("gzip"))
    return runInflate(16 + MAX_WBITS);
  if (enc.contains("deflate")) {
    if (runInflate(MAX_WBITS))
      return true;
    return runInflate(-MAX_WBITS);
  }
  return false;
}

QByteArray sanitizeSetCookieHeader(const QByteArray &cookieValue) {
  const QList<QByteArray> parts = cookieValue.split(';');
  QList<QByteArray> kept;
  kept.reserve(parts.size());
  for (int i = 0; i < parts.size(); ++i) {
    const QByteArray trimmed = parts[i].trimmed();
    if (i == 0) {
      kept.append(trimmed);
      continue;
    }
    if (trimmed.isEmpty())
      continue;
    const QByteArray lower = trimmed.toLower();
    if (lower == "secure" || lower == "partitioned" ||
        lower.startsWith("samesite="))
      continue;
    kept.append(trimmed);
  }
  return kept.join("; ");
}

QByteArray rewriteHttpsReferences(const QByteArray &data) {
  QString s;
  bool wasUtf8 = true;
  decodeTextUtf8OrLatin1(data, s, wasUtf8);
  static const QRegularExpression httpsRe(
      QStringLiteral("https://"), QRegularExpression::CaseInsensitiveOption);
  static const QRegularExpression escapedHttpsRe(
      QStringLiteral("https:\\\\/\\\\/"),
      QRegularExpression::CaseInsensitiveOption);
  s.replace(httpsRe, QStringLiteral("http://"));
  s.replace(escapedHttpsRe, QStringLiteral("http:\\/\\/"));
  return encodeTextMatching(s, wasUtf8);
}

QByteArray rewriteHtmlCompatibility(const QByteArray &html) {
  QString s;
  bool wasUtf8 = true;
  decodeTextUtf8OrLatin1(html, s, wasUtf8);
  // Strip restrictive meta headers that block downgraded HTTP resources.
  static const QRegularExpression metaCspRe(
      QStringLiteral("<meta\\b[^>]*http-equiv\\s*=\\s*[\"']?"
                     "(?:content-security-policy|upgrade-insecure-requests)"
                     "[\"']?[^>]*>"),
      QRegularExpression::CaseInsensitiveOption |
          QRegularExpression::DotMatchesEverythingOption);
  s.remove(metaCspRe);

  // Unwrap <noscript> fallback blocks while preserving JS-required meta-refresh redirects.
  static const QRegularExpression noscriptBlockRe(
      QStringLiteral("<noscript\\b[^>]*>(.*?)</noscript\\s*>"),
      QRegularExpression::CaseInsensitiveOption |
          QRegularExpression::DotMatchesEverythingOption);
  static const QRegularExpression metaRefreshRe(
      QStringLiteral("<meta\\b[^>]*http-equiv\\s*=\\s*[\"']?refresh[\"']?"),
      QRegularExpression::CaseInsensitiveOption);
  QString unwrapped;
  unwrapped.reserve(s.size());
  int lastPos = 0;
  auto it = noscriptBlockRe.globalMatch(s);
  while (it.hasNext()) {
    const auto m = it.next();
    unwrapped.append(s.mid(lastPos, m.capturedStart() - lastPos));
    lastPos = m.capturedEnd();
    const QString inner = m.captured(1);
    if (metaRefreshRe.match(inner).hasMatch())
      unwrapped.append(m.captured(0));
    else
      unwrapped.append(inner);
  }
  unwrapped.append(s.mid(lastPos));

  QByteArray bytes = rewriteHttpsReferences(encodeTextMatching(unwrapped, wasUtf8));
  bytes = rewriteLazyImgTags(bytes);
  return bytes;
}

bool transcodeModernImage(const QByteArray &data, const QByteArray &contentType,
                          QByteArray &outBytes, QByteArray &outContentType) {
  const QByteArray ctLower = contentType.toLower();
  const bool wantWebp = ctLower.contains("image/webp") || isWebPBytes(data);
  const bool wantAvif = ctLower.contains("image/avif") || isAvifBytes(data);
  if (!wantWebp && !wantAvif)
    return false;
  QImage img;
  {
    QByteArray copy = data;
    QBuffer inBuf(&copy);
    inBuf.open(QIODevice::ReadOnly);
    QImageReader reader(&inBuf);
    const QSize sz = reader.size();
    if (sz.isValid()) {
      if (sz.width() <= 0 || sz.height() <= 0 ||
          sz.width() > kMaxImageDimension || sz.height() > kMaxImageDimension ||
          qint64(sz.width()) * qint64(sz.height()) > kMaxImagePixels) {
        return false;
      }
      img = reader.read();
    }
  }
  if (img.isNull() && wantWebp)
    img = decodeWebPViaDynamicLib(data);
  if (img.isNull() || img.width() <= 0 || img.height() <= 0 ||
      img.width() > kMaxImageDimension || img.height() > kMaxImageDimension ||
      qint64(img.width()) * qint64(img.height()) > kMaxImagePixels)
    return false;
  QBuffer buf(&outBytes);
  outBytes.clear();
  buf.open(QIODevice::WriteOnly);
  if (hasTransparentPixel(img)) {
    if (!img.save(&buf, "PNG"))
      return false;
    outContentType = "image/png";
  } else {
    const QImage rgb = img.convertToFormat(QImage::Format_RGB888);
    if (!rgb.save(&buf, "JPG", 85))
      return false;
    outContentType = "image/jpeg";
  }
  return !outBytes.isEmpty();
}

HttpResponse downgradeResponse(const HttpResponse &upstream,
                               const QByteArray &requestPath,
                               bool isHeadRequest) {
  HttpResponse out;
  if (upstream.statusCode == 308) {
    out.statusCode = 301;
    out.reasonPhrase = "Moved Permanently";
  } else {
    out.statusCode = upstream.statusCode;
    out.reasonPhrase = upstream.reasonPhrase.isEmpty()
                           ? QByteArray("OK")
                           : sanitizeWireLine(upstream.reasonPhrase);
  }
  out.body = isHeadRequest ? QByteArray() : upstream.body;

  QByteArray contentType = headerValue(upstream.headers, "Content-Type");
  const QByteArray mimeLower = contentType.split(';').first().trimmed().toLower();
  QByteArray newContentType = contentType;

  if (!isHeadRequest && !out.body.isEmpty()) {
    QByteArray transcoded, transcodedMime;
    if (transcodeModernImage(out.body, mimeLower, transcoded, transcodedMime)) {
      out.body = transcoded;
      newContentType = transcodedMime;
    } else if (isHtmlMime(mimeLower)) {
      out.body = rewriteHtmlCompatibility(out.body);
    } else if (isTextRewriteType(mimeLower, requestPath, out.body)) {
      out.body = rewriteHttpsReferences(out.body);
    }
  }

  for (const auto &h : upstream.headers) {
    const QByteArray k = h.first.toLower();
    if (k == "strict-transport-security" || k == "content-security-policy" ||
        k == "content-security-policy-report-only" ||
        k == "upgrade-insecure-requests" || k == "transfer-encoding" ||
        k == "content-encoding" || k == "content-length" ||
        k == "connection" || k == "keep-alive" || k == "alt-svc" ||
        k == "public-key-pins" || k == "expect-ct" ||
        k == "cross-origin-opener-policy" ||
        k == "cross-origin-embedder-policy" ||
        k == "cross-origin-resource-policy")
      continue;
    if (k == "content-type") {
      if (!newContentType.isEmpty())
        out.headers.emplaceBack("Content-Type", newContentType);
      continue;
    }
    if (k == "location" || k == "content-location") {
      out.headers.emplaceBack(h.first, rewriteHttpsReferences(h.second));
      continue;
    }
    if (k == "set-cookie") {
      out.headers.emplaceBack("Set-Cookie", sanitizeSetCookieHeader(h.second));
      continue;
    }
    out.headers.append(h);
  }
  if (!newContentType.isEmpty() &&
      headerValue(out.headers, "Content-Type").isEmpty()) {
    out.headers.emplaceBack("Content-Type", newContentType);
  }
  if (isHeadRequest) {
    const QByteArray origLen = headerValue(upstream.headers, "Content-Length");
    out.headers.emplaceBack("Content-Length", origLen.isEmpty() ? QByteArray("0") : origLen);
  } else {
    out.headers.emplaceBack("Content-Length", QByteArray::number(out.body.size()));
  }
  out.headers.emplaceBack("Connection", "close");
  return out;
}

QByteArray serializeHttpResponse(const HttpResponse &resp,
                                 const QByteArray &httpVersion,
                                 bool isHeadRequest) {
  QByteArray out;
  out.append(httpVersion.startsWith("HTTP/1.0") ? "HTTP/1.0 " : "HTTP/1.1 ");
  out.append(QByteArray::number(resp.statusCode));
  out.append(' ');
  out.append(resp.reasonPhrase.isEmpty() ? QByteArray("OK")
                                         : sanitizeWireLine(resp.reasonPhrase));
  out.append("\r\n");
  bool hasLength = false;
  bool hasConn = false;
  for (const auto &h : resp.headers) {
    if (!isValidHeaderName(h.first))
      continue;
    if (h.first.compare("Content-Length", Qt::CaseInsensitive) == 0)
      hasLength = true;
    if (h.first.compare("Connection", Qt::CaseInsensitive) == 0)
      hasConn = true;
    out.append(h.first);
    out.append(": ");
    out.append(sanitizeWireLine(h.second));
    out.append("\r\n");
  }
  if (!hasLength) {
    out.append("Content-Length: ");
    out.append(QByteArray::number(resp.body.size()));
    out.append("\r\n");
  }
  if (!hasConn)
    out.append("Connection: close\r\n");
  out.append("\r\n");
  if (!isHeadRequest)
    out.append(resp.body);
  return out;
}

Server::Server(QObject *parent) : QObject(parent) {}

Server::~Server() { stop(); }

bool Server::start() {
  stop();
  sessionsRoot = new QObject(this);
  tcpServer = new QTcpServer(this);
  tcpServer->setProxy(QNetworkProxy::NoProxy);
  if (!tcpServer->listen(QHostAddress::LocalHost, 0)) {
    stop();
    return false;
  }
  boundPort = tcpServer->serverPort();
  connect(tcpServer, &QTcpServer::newConnection, this,
          &Server::handleNewConnection);
  return true;
}

void Server::stop() {
  boundPort = 0;
  if (tcpServer) {
    tcpServer->close();
    tcpServer->deleteLater();
    tcpServer = nullptr;
  }
  if (sessionsRoot) {
    delete sessionsRoot;
    sessionsRoot = nullptr;
  }
  activeSessions = 0;
}

bool Server::isRunning() const {
  return tcpServer && tcpServer->isListening() && boundPort > 0;
}

void Server::handleNewConnection() {
  while (tcpServer && tcpServer->hasPendingConnections()) {
    QTcpSocket *sock = tcpServer->nextPendingConnection();
    if (!sock)
      continue;
    if (activeSessions >= kMaxConcurrentSessions) {
      const QByteArray busy = serializeHttpResponse(
          makeErrorResponse(503, "Service Unavailable",
                            "Retro Web Proxy connection limit reached.\n"));
      sock->write(busy);
      sock->flush();
      sock->disconnectFromHost();
      connect(sock, &QTcpSocket::disconnected, sock, &QObject::deleteLater);
      QTimer::singleShot(1000, sock, &QObject::deleteLater);
      continue;
    }
    new ProxySession(sock, allowLoopbackForTest, disableHttpsUpgradeForTest,
                     &activeSessions, sessionsRoot ? sessionsRoot : static_cast<QObject *>(this));
  }
}

} // namespace WebProxy
