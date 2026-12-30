// SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
#include "probe_widget.hpp"

#include <QApplication>
#include <QDomDocument>
#include <QFile>
#include <QImage>
#include <QPainter>
#include <QPixmap>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QSslSocket>
#include <QSvgRenderer>
#include <QTest>

#include <cstdio>
#include <cstring>

int main(int argc, char *argv[]) {
  const char *expected_ssl_prefix = nullptr;
  const char *dump_maps_path = nullptr;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--expected-ssl-prefix") == 0 && i + 1 < argc) {
      expected_ssl_prefix = argv[++i];
    } else if (std::strcmp(argv[i], "--dump-maps") == 0 && i + 1 < argc) {
      dump_maps_path = argv[++i];
    }
  }

  QApplication app(argc, argv);

  if (std::strcmp(QT_VERSION_STR, "5.15.19") != 0 || std::strcmp(qVersion(), "5.15.19") != 0) {
    std::fprintf(stderr, "ERROR: Qt version mismatch compile=%s runtime=%s\n", QT_VERSION_STR, qVersion());
    return 1;
  }
  if (!QSslSocket::supportsSsl()) {
    std::fprintf(stderr, "ERROR: QSslSocket::supportsSsl() is false\n");
    return 2;
  }
  const QByteArray ssl_ver = QSslSocket::sslLibraryVersionString().toUtf8();
  if (expected_ssl_prefix != nullptr && !ssl_ver.contains(expected_ssl_prefix)) {
    std::fprintf(stderr, "ERROR: OpenSSL version \"%s\" missing prefix \"%s\"\n",
                 ssl_ver.constData(), expected_ssl_prefix);
    return 3;
  }

  // Exercise moc (Q_OBJECT signal/slot) + uic (Ui::ProbePanel) + QWidget::grab
  ProbeWidget widget;
  int observed = 0;
  QObject::connect(&widget, &ProbeWidget::pong, [&](int v) { observed = v; });
  widget.onPing();
  if (observed != 1 || widget.pingCount() != 1) {
    std::fprintf(stderr, "ERROR: moc signal/slot round-trip failed\n");
    return 4;
  }
  const QPixmap pm = widget.grab();
  if (pm.isNull() || pm.width() <= 0 || pm.height() <= 0) {
    std::fprintf(stderr, "ERROR: uic widget grab failed\n");
    return 5;
  }

  // Exercise rcc (:/xgc/badge.svg) + Qt5::Svg
  QSvgRenderer svg(QStringLiteral(":/xgc/badge.svg"));
  if (!svg.isValid()) {
    std::fprintf(stderr, "ERROR: rcc + Qt5::Svg failed to load :/xgc/badge.svg\n");
    return 6;
  }
  QImage img(32, 32, QImage::Format_ARGB32_Premultiplied);
  img.fill(Qt::transparent);
  {
    QPainter p(&img);
    svg.render(&p);
  }
  if (qBlue(img.pixel(16, 16)) < 180) {
    std::fprintf(stderr, "ERROR: SVG rendered pixel mismatch\n");
    return 7;
  }

  // Exercise Qt5::Xml
  QDomDocument doc;
  if (!doc.setContent(QByteArray("<sdk consumer=\"external\" qt=\"5.15.19\"/>"))) {
    std::fprintf(stderr, "ERROR: Qt5::Xml failed\n");
    return 8;
  }

  // Exercise Qt5::Sql + sqldrivers/libqsqlite.so plugin (proves 1-to-1 plugin parity!)
  {
    QSqlDatabase db = QSqlDatabase::addDatabase(QStringLiteral("QSQLITE"), QStringLiteral("xgc_probe_conn"));
    db.setDatabaseName(QStringLiteral(":memory:"));
    if (!db.open()) {
      std::fprintf(stderr, "ERROR: Qt5::Sql QSQLITE open failed\n");
      return 9;
    }
    QSqlQuery q(db);
    if (!q.exec(QStringLiteral("CREATE TABLE t(v INT)")) ||
        !q.exec(QStringLiteral("INSERT INTO t VALUES (51519)")) ||
        !q.exec(QStringLiteral("SELECT v FROM t")) || !q.next() || q.value(0).toInt() != 51519) {
      std::fprintf(stderr, "ERROR: Qt5::Sql QSQLITE query failed\n");
      return 10;
    }
    db.close();
  }
  QSqlDatabase::removeDatabase(QStringLiteral("xgc_probe_conn"));

  // Exercise Qt5::Test helper header/symbol linkage
  QTest::qWait(1);

  if (dump_maps_path != nullptr) {
    QFile maps_in(QStringLiteral("/proc/self/maps"));
    QFile maps_out(QString::fromUtf8(dump_maps_path));
    if (!maps_in.open(QIODevice::ReadOnly) || !maps_out.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
      std::fprintf(stderr, "ERROR: Failed to dump /proc/self/maps\n");
      return 11;
    }
    maps_out.write(maps_in.readAll());
    maps_out.close();
  }

  std::printf("external_sdk_probe=OK qt=%s ssl=%s qpa=%s sql=QSQLITE\n",
              qVersion(), ssl_ver.constData(), QGuiApplication::platformName().toUtf8().constData());
  return 0;
}
