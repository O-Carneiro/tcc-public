# Telemetria de uso opt-in para o kworkflow com OpenTelemetry

Trabalho de conclusão de curso (MAC0499, IME-USP) de Octávio Gomes Carneiro, orientado por David
Tadokoro e coorientado por Paulo Meirelles. Este repositório traz o texto do trabalho e, como submódulos, o código que ele descreve.

| caminho | o que é |
|---|---|
| `tcc_v3/` | o texto, em LaTeX, no modelo do CCSL/IME-USP |
| `kworkflow/` | submódulo: o fork do [kworkflow](https://github.com/kworkflow/kworkflow), branch `telemetry` ([O-Carneiro/kworkflow](https://github.com/O-Carneiro/kworkflow/tree/telemetry)) |
| `kw_telemetry/` | submódulo: o kw_tele, o Collector, o backend e a demonstração ([O-Carneiro/kw_telemetry](https://github.com/O-Carneiro/kw_telemetry)) |

## Clonar

```sh
git clone --recurse-submodules https://github.com/O-Carneiro/tcc-public
cd tcc-public
```

Sem `--recurse-submodules`, os diretórios `kworkflow/` e `kw_telemetry/` ficam vazios. Para trazê-los
depois, rode `git submodule update --init`.

## O texto

O PDF de cada versão está nas [releases](https://github.com/O-Carneiro/tcc-public/releases). Para
compilar (TeX Live com `biber`):

```sh
( cd tcc_v3 && latexmk -pdf main.tex )
```

## Instalar o kw com o kw_tele

O `setup.sh` do kw instala o kw e o kw_tele. Por padrão, baixa o kw_tele da última release do
kw_telemetry. Se o download falhar, o setup avisa e segue sem o kw_tele. Com `KW_TELE_PATH`, o setup
monta o kw_tele a partir do submódulo:

```sh
( cd kworkflow && ./setup.sh -i )
( cd kworkflow && KW_TELE_PATH=../kw_telemetry/kw_tele ./setup.sh -i )
```

## Rodar os testes

As três suítes, como na seção de testes do capítulo 6 do texto:

```sh
( cd kworkflow && ./run_tests.sh test \
    'lib/telemetry_test|unit/telemetry_test|'\
'unit/telemetry_dispatch_test|unit/setup_kw_tele_test|'\
'unit/build_modules_test' )

( cd kw_telemetry/kw_tele && python3 -m venv .venv &&
    .venv/bin/pip install -r requirements-dev.txt &&
    .venv/bin/python -m pytest -q -m "not slow" )

( cd kw_telemetry/server/sink && python3 -m venv .venv &&
    .venv/bin/pip install -r requirements.txt -r requirements-dev.txt &&
    .venv/bin/python -m pytest -q )
```

- **kw:** só roda no Linux e usa o `shunit2` (ver `kworkflow/documentation/content/tests.rst`). No ambiente
  usado neste trabalho (Debian), os pacotes foram `bash`, `shunit2`, `sqlite3`, `python3`, `bc`, `fish`,
  `bsdmainutils`, `libxml-xpath-perl`, `git`, `rsync`, `util-linux`, `coreutils` e `procps`.
- **kw_tele:** precisa do Python 3.10 ou mais novo. O kw_tele só usa a biblioteca padrão. O
  `requirements-dev.txt` traz só o `pytest`. Os testes leem o esquema real do kw no submódulo `kworkflow/` e
  falham sem ele. `-m "not slow"` deixa de fora o único teste lento, que espera o prazo de 60 segundos do
  envio.
- **backend:** precisa do Python 3.10 ou mais novo. As dependências estão nos dois arquivos `requirements`.

## Demonstração de ponta a ponta

`kw_telemetry/server/demo/run.sh` roda o kw de verdade, o kw_tele, o Collector e o backend sobre dados de uso
simulados (MOCK), e confere que os registros consentidos chegam ao backend uma vez só. Precisa de Linux, Docker
com compose, `sqlite3`, `python3` (3.10 ou mais novo), `curl`, `setsid`, `timeout` e `flock`. Acha o kw
em `KW_REPO`, por padrão `../kworkflow` a partir de `kw_telemetry/`, que é o submódulo ao lado. Detalhes em
[kw_telemetry/server/demo/README.md](https://github.com/O-Carneiro/kw_telemetry/blob/main/server/demo/README.md).

## Licenças

O kw e o kw_telemetry são GPL-2.0-or-later (ver o `LICENSE` de cada submódulo). O modelo LaTeX em `tcc_v3/`
é MIT (`tcc_v3/LICENSE`).
