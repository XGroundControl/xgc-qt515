# SPDX-License-Identifier: LGPL-3.0-only OR GPL-3.0-only WITH Qt-GPL-exception-1.0
# Thin disposable Qt 5.15.19 builder layer on top of pinned xgc2-build-{focal,noble}-dev base image.
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

ARG DISTRO=focal
ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Etc/UTC

COPY ci/apt-host-${DISTRO}.txt /tmp/apt-host.txt
RUN apt-get update \
    && xargs -r apt-get install -y --no-install-recommends < /tmp/apt-host.txt \
    && rm -rf /var/lib/apt/lists/* /tmp/apt-host.txt
