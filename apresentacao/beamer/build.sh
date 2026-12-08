#!/bin/sh
cd "$(dirname "$0")" && latexmk -pdf -interaction=nonstopmode -halt-on-error apresentacao.tex >/dev/null 2>&1 || { grep -A5 '^!' apresentacao.log; exit 1; }
grep 'Output written' apresentacao.log
