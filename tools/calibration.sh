#!/bin/sh
# Records what DJI Mimo tells the camera while you press Gimbal Auto Calibration, and keeps only
# the gimbal commands in "calibration-log.txt" on the Desktop. Needs no Xcode. Nothing is sent
# anywhere; the full recording is deleted at the end.
set -e
export UV_SYSTEM_CERTS=1 PATH="$HOME/.local/bin:$PATH"
command -v uv >/dev/null 2>&1 || { echo "Ставлю вспомогательную программу uv…"; curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1; }
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
curl -LsSf -o "$dir/log.py" https://raw.githubusercontent.com/chatokhine-ops/pocket-arrows/main/tools/calibration_log.py
echo "Готовлю запись, первый раз это займёт пару минут…"
uv run --quiet --no-project --python 3.12 --with pymobiledevice3 python "$dir/log.py" "$dir" </dev/tty
