#!/bin/sh
# The default suite uses synthetic quota cards, an ephemeral loopback server,
# a scratch XDG directory and synthetic secret values. Do not run Live or Render in CI.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
XDG_CONFIG_HOME=$(mktemp -d "${TMPDIR:-$PWD/build}/quotapace-test.XXXXXX")
export XDG_CONFIG_HOME
trap 'rm -rf "$XDG_CONFIG_HOME"' EXIT
/usr/bin/python3 -B Tests/test_metadata.py
/usr/bin/python3 -B Tests/test_bundle.py
sh test.sh
sh Tests/run.sh Server
sh Tests/run.sh Command
/usr/bin/python3 -B Tests/fixture.py
sh build.sh
codesign --verify --strict --verbose=2 build/QuotaPace.app
/usr/bin/python3 -B Tests/cli.py