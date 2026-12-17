#!/usr/bin/env python3
"""Taxa de falha por módulo redesenhada para tela, em SVG, só com a biblioteca padrão. DADOS SIMULADOS.
Mesma seleção de escrita/diagramas/fonte/graficos_cap7.py (F7.4).
Uso: grafico_falha.py <modulos_falha.csv> <saida.svg>"""
import csv
import re
import sys

PLANTADOS = {"SND_UA101_NOODLE", "CCP_CRYPTOFU", "ADF7242_BEETLE", "VHOST_SCSI_ZEBRA", "I2C_LJCARROT"}
TOPO = 10

with open(sys.argv[1], newline="") as f:
    linhas = [(l["module"], int(l["failures"]) / int(l["executions"])) for l in csv.DictReader(f)
              if l["command_label"] == "build" and not re.fullmatch(r"MOCK_\d+|DEMO", l["module"])]
linhas.sort(key=lambda l: (-l[1], l[0]))
topo, resto = linhas[:TOPO], linhas[TOPO:]
media = 100 * sum(t for _, t in resto) / len(resto)

W, H, X0, BASE, ALT, PASSO, LARG = 1160, 470, 90, 300, 280, 96, 66
out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
       'font-family="Inter, sans-serif" fill="#1b1f24">',
       '<defs><pattern id="h" width="10" height="10" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
       '<rect width="10" height="10" fill="#fff"/><line x1="0" y1="0" x2="0" y2="10" stroke="#1b1f24" '
       'stroke-width="3"/></pattern></defs>']
y = lambda v: BASE - ALT * v / 70
for v in (0, 20, 40, 60):
    out.append(f'<line x1="{X0}" x2="{W}" y1="{y(v)}" y2="{y(v)}" stroke="#c8ccd2"/>'
               f'<text x="{X0 - 12}" y="{y(v) + 7}" font-size="21" text-anchor="end">{v}%</text>')


def barra(i, valor, rotulos, cor, forte):
    x = X0 + 16 + i * PASSO
    meio = x + LARG / 2
    peso = ' font-weight="700"' if forte else ""
    out.append(f'<rect x="{x}" y="{y(valor)}" width="{LARG}" height="{BASE - y(valor)}" fill="{cor}" stroke="#1b1f24"/>')
    out.append(f'<text x="{meio}" y="{y(valor) - 9}" font-size="23" text-anchor="middle"{peso}>{valor:.0f}%</text>')
    for k, r in enumerate(rotulos):
        out.append(f'<text transform="translate({meio + 8},{BASE + 22 + 24 * k}) rotate(-35)" font-size="21" '
                   f'text-anchor="end"{peso}>{r}</text>')


for i, (nome, taxa) in enumerate(topo):
    p = nome in PLANTADOS
    barra(i, 100 * taxa, [nome.lower()], "#0b4f8a" if p else "#d5d9de", p)
barra(TOPO, media, ["média dos", f"outros {len(resto)}"], "url(#h)", False)
out.append("</svg>")
open(sys.argv[2], "w").write("\n".join(out))
print(len(resto), f"{media:.1f}", [(n, round(100 * t)) for n, t in topo])
