#!/bin/bash
# Record/check the watch contract in an isolated home, with no listening transport.
set -eu
if [ "$#" -lt 1 ]; then
  printf 'Usage: HERMES_PYTHON=<venv-python> HERMES_CORE=<core-checkout> %s <plugin-checkout> [--check] [--output path]\n' "$0" >&2
  exit 2
fi
python=${HERMES_PYTHON:?Set HERMES_PYTHON to the plugin tests Python interpreter}
core=${HERMES_CORE:?Set HERMES_CORE to a Hermes core checkout}
plugin=$1
shift
here=$(cd "$(dirname "$0")" && pwd)
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/watch-contract.XXXXXX")
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/user/.hermes/logs" "$sandbox/tmp"
env -i PATH="$(dirname "$python"):/usr/bin:/bin:/usr/sbin:/sbin" \
  HOME="$sandbox/user" HERMES_HOME="$sandbox/user/.hermes" HERMES_AGENT="$core" PYTHONPATH="$core" \
  PYTHONDONTWRITEBYTECODE=1 HERMES_DISABLE_LAZY_INSTALLS=1 TZ=UTC LANG=en_US.UTF-8 PYTHONHASHSEED=0 TMPDIR="$sandbox/tmp" \
  "$python" "$here/watch-contract-record.py" --plugin "$plugin" "$@"
