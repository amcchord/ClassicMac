#pragma once
#include <QImage>
#include <QRectF>
#include <QSize>
#include <QtMath>
#include <algorithm>
#include <cmath>
#include <vector>

namespace NativeDisplay {
// Windows chrome uses whole-pixel UI zoom. Guest pixels use the closest
// integral device-pixel zoom; the driver changes resolution to fill the view.
inline int preferredZoom(qreal dpr) { return std::max(1, qRound(dpr)); }
inline QSize requestedSize(QSize viewport, qreal dpr, int alignment, int zoomOverride = 0,
                           QSize minimum = {512, 384}, QSize maximum = {3840, 2160}) {
  int zoom = zoomOverride > 0 ? zoomOverride : preferredZoom(dpr);
  while (zoom > 1 && (qFloor(viewport.width() * dpr) < minimum.width() * zoom ||
                       qFloor(viewport.height() * dpr) < minimum.height() * zoom))
    --zoom;
  int w = std::clamp(qFloor(viewport.width() * dpr) / zoom, minimum.width(), maximum.width());
  int h = std::clamp(qFloor(viewport.height() * dpr) / zoom, minimum.height(), maximum.height());
  return {w / alignment * alignment, h};
}
inline QRectF imageRect(QSize viewport, QSize source, qreal dpr,
                       bool fitWindow = false, int zoomOverride = 0) {
  if (source.isEmpty() || viewport.isEmpty() || dpr <= 0)
    return {};
  // A fractional child origin can leave only floor(size * DPR) visible
  // device pixels. Rounding up clips the last guest row/column at 125/175%.
  QSize pixels(qFloor(viewport.width() * dpr),
               qFloor(viewport.height() * dpr));
  const qreal fit = std::min(qreal(pixels.width()) / source.width(),
                            qreal(pixels.height()) / source.height());
  const qreal zoom = fitWindow ? fit :
                     zoomOverride > 0 ? std::min(std::floor(fit), qreal(zoomOverride)) : std::floor(fit);
  const qreal sharpZoom = fitWindow ? zoom : std::max(qreal(1), zoom);
  QSize target(qRound(source.width() * sharpZoom), qRound(source.height() * sharpZoom));
  return {std::max(0.0, std::floor((pixels.width() - target.width()) / 2.0)) / dpr,
          std::max(0.0, std::floor((pixels.height() - target.height()) / 2.0)) / dpr,
          target.width() / dpr, target.height() / dpr};
}

// Clean-room area-coverage sharp-bilinear resampling.
// Each destination pixel integrates the exact sub-pixel overlap with source
// texels along X and Y independently (separable 2-pass fixed-point box/area
// filter): interior pixels stay 100% razor-sharp with zero blur, while only
// straddling texel boundaries blend proportionally to area overlap.
inline QImage sharpBilinearScale(const QImage &src, QSize dstSize) {
  if (src.isNull() || src.width() <= 0 || src.height() <= 0 ||
      dstSize.width() <= 0 || dstSize.height() <= 0)
    return {};
  if (src.size() == dstSize)
    return src;
  const QImage rgb = (src.format() == QImage::Format_RGB32 ||
                      src.format() == QImage::Format_ARGB32)
                         ? src
                         : src.convertToFormat(QImage::Format_RGB32);
  const int srcW = rgb.width();
  const int srcH = rgb.height();
  const int dstW = dstSize.width();
  const int dstH = dstSize.height();

  constexpr int kShift = 14;
  constexpr int kOne = 1 << kShift;
  constexpr int kHalf = 1 << (kShift - 1);

  struct Span {
    int start = 0;
    int count = 0;
    int weightOffset = 0;
  };
  auto buildAxis = [kOne](int sLen, int dLen, std::vector<Span> &spans,
                          std::vector<quint16> &weights) {
    spans.resize(size_t(dLen));
    weights.clear();
    weights.reserve(size_t(dLen) * 2);
    const double ratio = double(sLen) / double(dLen);
    const double invSpan = double(dLen) / double(sLen);
    for (int d = 0; d < dLen; ++d) {
      const double s0 = double(d) * ratio;
      const double s1 = double(d + 1) * ratio;
      const int first = std::clamp(int(std::floor(s0)), 0, sLen - 1);
      int last = std::clamp(int(std::ceil(s1)) - 1, first, sLen - 1);
      // Avoid zero-overlap trailing tap caused by floating-point rounding.
      while (last > first && double(last) >= s1 - 1e-12)
        --last;
      const int offset = int(weights.size());
      int sum = 0;
      int maxIdx = 0;
      int maxVal = -1;
      for (int k = first; k <= last; ++k) {
        const double ov =
            std::max(0.0, std::min(s1, double(k + 1)) - std::max(s0, double(k)));
        const int w = std::max(0, int(std::lround(ov * invSpan * kOne)));
        weights.push_back(quint16(w));
        sum += w;
        if (w > maxVal) {
          maxVal = w;
          maxIdx = int(weights.size()) - 1;
        }
      }
      const int diff = kOne - sum;
      if (diff != 0 && maxIdx >= offset && maxIdx < int(weights.size())) {
        weights[size_t(maxIdx)] =
            quint16(std::clamp(int(weights[size_t(maxIdx)]) + diff, 0, kOne));
      }
      spans[size_t(d)] = {first, last - first + 1, offset};
    }
  };

  std::vector<Span> xSpans, ySpans;
  std::vector<quint16> xWeights, yWeights;
  buildAxis(srcW, dstW, xSpans, xWeights);
  buildAxis(srcH, dstH, ySpans, yWeights);

  // Horizontal pass: src (srcW x srcH) -> horiz (dstW x srcH)
  QImage horiz(dstW, srcH, QImage::Format_RGB32);
  for (int y = 0; y < srcH; ++y) {
    const auto *srow = reinterpret_cast<const quint32 *>(rgb.constScanLine(y));
    auto *drow = reinterpret_cast<quint32 *>(horiz.scanLine(y));
    for (int x = 0; x < dstW; ++x) {
      const Span &sp = xSpans[size_t(x)];
      if (sp.count == 1) {
        drow[x] = srow[sp.start] | 0xff000000u;
      } else {
        quint32 r = 0, g = 0, b = 0;
        const quint16 *w = xWeights.data() + sp.weightOffset;
        for (int i = 0; i < sp.count; ++i) {
          const quint32 px = srow[sp.start + i];
          const quint32 wi = w[i];
          r += ((px >> 16) & 0xffu) * wi;
          g += ((px >> 8) & 0xffu) * wi;
          b += (px & 0xffu) * wi;
        }
        drow[x] = 0xff000000u | (((r + kHalf) >> kShift) << 16) |
                  (((g + kHalf) >> kShift) << 8) | ((b + kHalf) >> kShift);
      }
    }
  }

  // Vertical pass: horiz (dstW x srcH) -> out (dstW x dstH)
  QImage out(dstW, dstH, QImage::Format_RGB32);
  for (int y = 0; y < dstH; ++y) {
    const Span &sp = ySpans[size_t(y)];
    auto *drow = reinterpret_cast<quint32 *>(out.scanLine(y));
    if (sp.count == 1) {
      const auto *srow =
          reinterpret_cast<const quint32 *>(horiz.constScanLine(sp.start));
      std::copy(srow, srow + dstW, drow);
    } else {
      const quint16 *w = yWeights.data() + sp.weightOffset;
      for (int x = 0; x < dstW; ++x) {
        quint32 r = 0, g = 0, b = 0;
        for (int i = 0; i < sp.count; ++i) {
          const quint32 px =
              reinterpret_cast<const quint32 *>(horiz.constScanLine(sp.start + i))[x];
          const quint32 wi = w[i];
          r += ((px >> 16) & 0xffu) * wi;
          g += ((px >> 8) & 0xffu) * wi;
          b += (px & 0xffu) * wi;
        }
        drow[x] = 0xff000000u | (((r + kHalf) >> kShift) << 16) |
                  (((g + kHalf) >> kShift) << 8) | ((b + kHalf) >> kShift);
      }
    }
  }
  return out;
}
} // namespace NativeDisplay
