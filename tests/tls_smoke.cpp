// SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
#include <QApplication>
#include <QCoreApplication>
#include <QDomDocument>
#include <QFile>
#include <QImage>
#include <QPainter>
#include <QPixmap>
#include <QSslSocket>
#include <QSvgRenderer>
#include <QWidget>

#include <cstdio>
#include <cstring>
#include <memory>

int main(int argc, char *argv[]) {
  bool gui_mode = false;
  const char *expected_ssl_prefix = nullptr;
  const char *dump_maps_path = nullptr;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--gui") == 0) {
      gui_mode = true;
    } else if (std::strcmp(argv[i], "--expected-ssl-prefix") == 0 && i + 1 < argc) {
      expected_ssl_prefix = argv[++i];
    } else if (std::strcmp(argv[i], "--dump-maps") == 0 && i + 1 < argc) {
      dump_maps_path = argv[++i];
    } else if (std::strcmp(argv[i], "--version") == 0) {
      std::printf("qt515_tls_smoke Qt=%s (LGPL-3.0-only)\n", qVersion());
      return 0;
    }
  }

  std::unique_ptr<QCoreApplication> app;
  if (gui_mode) {
    app.reset(new QApplication(argc, argv));
  } else {
    app.reset(new QCoreApplication(argc, argv));
  }

  const char *runtime_ver = qVersion();
  const QByteArray ssl_ver = QSslSocket::sslLibraryVersionString().toUtf8();
  std::printf("QT_VERSION_STR=%s\n", QT_VERSION_STR);
  std::printf("qVersion=%s\n", runtime_ver);
  std::printf("supportsSsl=%s\n", QSslSocket::supportsSsl() ? "true" : "false");
  std::printf("sslLibraryVersionString=%s\n", ssl_ver.constData());

  if (std::strcmp(QT_VERSION_STR, "5.15.19") != 0 || std::strcmp(runtime_ver, "5.15.19") != 0) {
    std::fprintf(stderr, "ERROR: Qt version mismatch (compile=%s, runtime=%s)\n", QT_VERSION_STR, runtime_ver);
    return 1;
  }
  if (!QSslSocket::supportsSsl()) {
    std::fprintf(stderr, "ERROR: QSslSocket::supportsSsl() is false\n");
    return 2;
  }
  if (expected_ssl_prefix != nullptr && !ssl_ver.contains(expected_ssl_prefix)) {
    std::fprintf(stderr, "ERROR: OpenSSL version \"%s\" missing expected prefix \"%s\"\n",
                 ssl_ver.constData(), expected_ssl_prefix);
    return 3;
  }

  QDomDocument doc;
  if (!doc.setContent(QByteArray("<xgc><qt version=\"5.15.19\"/></xgc>"))) {
    std::fprintf(stderr, "ERROR: Qt5::Xml QDomDocument parse failed\n");
    return 4;
  }

  const QByteArray svg(
      "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"32\" height=\"32\">"
      "<rect x=\"4\" y=\"4\" width=\"24\" height=\"24\" fill=\"#22aa44\"/>"
      "</svg>");
  QSvgRenderer renderer(svg);
  if (!renderer.isValid()) {
    std::fprintf(stderr, "ERROR: Qt5::Svg QSvgRenderer failed\n");
    return 5;
  }
  QImage img(32, 32, QImage::Format_ARGB32_Premultiplied);
  img.fill(Qt::transparent);
  {
    QPainter painter(&img);
    renderer.render(&painter);
  }
  const QRgb px = img.pixel(16, 16);
  if (qAlpha(px) < 200 || qGreen(px) < 120) {
    std::fprintf(stderr, "ERROR: SVG pixel check failed (0x%08x)\n", static_cast<unsigned>(px));
    return 6;
  }

  if (gui_mode) {
    QWidget w;
    w.setWindowTitle(QStringLiteral("xgc-qt515 smoke"));
    w.resize(128, 64);
    const QPixmap pm = w.grab();
    if (pm.isNull() || pm.width() != 128 || pm.height() != 64) {
      std::fprintf(stderr, "ERROR: QWidget::grab() failed\n");
      return 7;
    }
    std::printf("qpaPlatform=%s\n", QGuiApplication::platformName().toUtf8().constData());
  }

  if (dump_maps_path != nullptr) {
    QFile maps_in(QStringLiteral("/proc/self/maps"));
    QFile maps_out(QString::fromUtf8(dump_maps_path));
    if (!maps_in.open(QIODevice::ReadOnly) || !maps_out.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
      std::fprintf(stderr, "ERROR: Failed to dump /proc/self/maps to %s\n", dump_maps_path);
      return 8;
    }
    maps_out.write(maps_in.readAll());
    maps_out.close();
  }

  std::printf("smoke=OK\n");
  return 0;
}
