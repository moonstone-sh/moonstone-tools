#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV_DIR="$SCRIPT_DIR/.venv"

if [[ -d "$VENV_DIR" ]]; then
    echo "venv already exists at $VENV_DIR"
    echo "Run: source $VENV_DIR/bin/activate"
    exit 0
fi

echo "Creating venv at $VENV_DIR..."
python3 -m venv "$VENV_DIR"
source "$VENV_DIR/bin/activate"

echo "Installing dependencies..."
pip install --upgrade pip
pip install -r "$SCRIPT_DIR/registry-requirements.txt"

echo ""
echo "venv ready at $VENV_DIR"
echo "Run: source $VENV_DIR/bin/activate"
echo "Then: python3 $SCRIPT_DIR/registry-builder.py"
