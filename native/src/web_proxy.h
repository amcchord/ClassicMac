#pragma once
#include <QByteArray>
#include <QHostAddress>
#include <QList>
#include <QObject>
#include <QPair>
#include <QString>
#include <QTcpServer>

namespace WebProxy {

struct ParsedRequest {
  bool valid = false;
  bool isConnect = false;
  QByteArray method;
  QString host;
  quint16 port = 80;
  QByteArray targetPath;
  QByteArray httpVersion;
  QList<QPair<QByteArray, QByteArray>> headers;
  QByteArray body;
};

struct HttpResponse {
  int statusCode = 200;
  QByteArray reasonPhrase = "OK";
  QList<QPair<QByteArray, QByteArray>> headers;
  QByteArray body;
};

// Pure helpers exposed for unit testing and reuse.
bool isBlockedAddress(const QHostAddress &addr);
bool isBlockedHostLiteral(const QString &host);
ParsedRequest parseHttpRequest(const QByteArray &rawHeaders,
                               const QByteArray &body = {});
bool decodeChunkedBody(const QByteArray &chunked, QByteArray &out,
                       qint64 maxBytes = 32 * 1024 * 1024);
bool decompressBody(const QByteArray &compressed, const QByteArray &encoding,
                    QByteArray &out, qint64 maxBytes = 32 * 1024 * 1024);
QByteArray sanitizeSetCookieHeader(const QByteArray &cookieValue);
QByteArray rewriteHttpsReferences(const QByteArray &data);
QByteArray rewriteHtmlCompatibility(const QByteArray &html);
bool transcodeModernImage(const QByteArray &data, const QByteArray &contentType,
                          QByteArray &outBytes, QByteArray &outContentType);
HttpResponse downgradeResponse(const HttpResponse &upstream,
                               const QByteArray &requestPath = {},
                               bool isHeadRequest = false);
QByteArray serializeHttpResponse(const HttpResponse &resp,
                                 const QByteArray &httpVersion = "HTTP/1.1",
                                 bool isHeadRequest = false);

class Server : public QObject {
  Q_OBJECT
public:
  explicit Server(QObject *parent = nullptr);
  ~Server() override;

  bool start();
  void stop();
  bool isRunning() const;
  quint16 port() const { return boundPort; }

  // Test-only hooks (never enabled in production).
  bool allowLoopbackForTest = false;
  bool disableHttpsUpgradeForTest = false;

private:
  QTcpServer *tcpServer = nullptr;
  QObject *sessionsRoot = nullptr;
  quint16 boundPort = 0;
  int activeSessions = 0;
  void handleNewConnection();
};

} // namespace WebProxy
