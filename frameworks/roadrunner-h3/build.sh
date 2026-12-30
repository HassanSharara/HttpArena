#!/usr/bin/env bash
# Builds the roadrunner entry's folder, its Dockerfile included, with this
# folder's src/roadrunner_httparena_app.erl in place of its own.
#
# Why from there: it is the same application with another listener. Its
# handlers, its version and its settings are in this repository once, so they
# cannot drift apart. Nothing is downloaded for it.
set -euo pipefail
cd "$(dirname "$0")"
tar -c --exclude=./src/roadrunner_httparena_app.erl -C ../roadrunner . -C ../roadrunner-h3 src \
    | docker build -t httparena-roadrunner-h3 -
