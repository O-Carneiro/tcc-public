#!/bin/sh
# Gera falha_modulo.svg, slides.pdf e slides.html. Uso: ./build.sh [modulos_falha.csv]
set -e
cd "$(dirname "$0")"
[ -n "$1" ] && python3 grafico_falha.py "$1" falha_modulo.svg
for f in pdf html; do
  CHROME_PATH="${CHROME_PATH:-/usr/bin/google-chrome}" npx -y @marp-team/marp-cli@4.5.1 --no-stdin \
    --theme tema.css --html --allow-local-files slides.md -o "slides.$f"
done
