// SPDX-License-Identifier: LicenseRef-XGC-NonCommercial-1.0
#pragma once

#include <QWidget>
#include "ui_probe_panel.h"

class ProbeWidget : public QWidget {
  Q_OBJECT

 public:
  explicit ProbeWidget(QWidget *parent = nullptr) : QWidget(parent) {
    ui_.setupUi(this);
  }

  int pingCount() const { return count_; }

 public slots:
  void onPing() {
    ++count_;
    emit pong(count_);
  }

 signals:
  void pong(int value);

 private:
  Ui::ProbePanel ui_{};
  int count_{0};
};
