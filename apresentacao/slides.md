---
marp: true
theme: tcc
paginate: true
lang: pt-BR
title: Telemetria de uso do kworkflow com OpenTelemetry
---
<!-- _class: capa -->
<!-- _paginate: false -->

# Telemetria de uso do kworkflow com OpenTelemetry

**Octávio Gomes Carneiro**

Orientador: David de Barros Tadokoro
Coorientador: Paulo Roberto Miranda Meirelles

MAC0499 · IME-USP · 2026

<!-- 0:20. O kw já registra as execuções de build e deploy, mas esse registro não sai da máquina. Este trabalho constrói o caminho para fora. -->

---

# O kw reúne o trabalho em volta do código do kernel

<div class="linha"><div class="caixa">configurar</div><div class="seta">→</div><div class="caixa novo">compilar<br><code>kw build</code></div><div class="seta">→</div><div class="caixa novo">instalar<br><code>kw deploy</code></div><div class="seta">→</div><div class="caixa">enviar patch</div></div>

Linux 7.3: **3.021** desenvolvedores, mais de **18 mil** commits

**kworkflow (kw):** software livre, em Bash, uma só interface de linha de comando

<!-- 0:40. Em volta do código há configurar, compilar, instalar numa máquina de teste e enviar patches. Cada desenvolvedor junta isso com scripts próprios; o kw reúne num lugar só. -->

---

# O kw já registra o próprio uso, mas só localmente

```
$ kw report --statistics --month
               Total  Max      Min      Average
Build             21 00:23:25 00:03:07 00:12:18
Deploy            15 00:01:10 00:00:28 00:00:45
```

Cada execução de `build` e `deploy`: operação, momento, duração e estado, em `kw.db` (SQLite)

Os autores apresentam o kw como **plataforma de pesquisa**

<div class="fim">Valores ilustrativos.</div>

<!-- 0:40. O registro já existe e vem ligado. Nada disso sai da máquina. -->

---

# Falta o caminho para o dado sair, e para ele mudar

<div class="col"><div>

**O artigo do kw já lista o que medir**

- hardware
- distribuição
- listas de destino dos patches

</div><div>

**Mas não diz como o dado sai**

- em que formato?
- por qual protocolo?

</div></div>

A lista pode **mudar** conforme a pesquisa avançar

<!-- 1:00. O uso registrado mostra o caminho que artefatos e relatos não mostram: quantas vezes compilou até dar certo. Hoje seria preciso pedir o kw.db à mão, o que não escala e leva tudo. A lista de dados pode mudar. -->

---

# O trabalho decide como o dado sai, não qual dado

**Contribuição:** um mecanismo extensível, consultável e opt-in de coleta, construído e validado no kw

| | Requisito |
|---|---|
| **R1** | Consentimento e filtro por campo, no cliente |
| **R2** | Fonte nova sem refazer o caminho |
| **R3** | Entrega confirmada, sem duplicar |
| **R4** | Não esperar o envio nem quebrar um comando |

<div class="fim">Build e deploy são o caso de demonstração.</div>

<!-- 0:45. Quais dados coletar cabe aos autores do kw e a quem pesquisa. Resumo em quatro requisitos, que voltam na validação. -->

---

# O OpenTelemetry traz um receptor pronto

<div class="linha"><div class="caixa">cliente</div><div class="seta">→<br></div><div class="caixa novo"><b>Collector</b>pronto, só configurado</div><div class="seta">→</div><div class="caixa">backend próprio</div></div>

- **OTLP** sobre HTTP, com corpo JSON
- **Reuso:** o receptor não precisa ser escrito
- **Adoção ampla:** várias plataformas recebem OTLP
- Sem SDK

<!-- 0:40. OpenTelemetry é um arcabouço de observabilidade, independente de fornecedor, graduado na CNCF em maio de 2026. O motivo central é o Collector; o segundo, a adoção do OTLP. -->

---

# A hipótese se sustentou contra três alternativas

| Alternativa | O que pesa contra |
|---|---|
| Servidor HTTP próprio | escrever e manter o receptor e o formato |
| Prometheus + Pushgateway | perde o momento do evento |
| PostHog | custo de operação |

O preço da escolha: Collector ainda em **0.x**; backend guarda **eventos individuais**

<div class="fim">Nove critérios, fixados antes de olhar as alternativas.</div>

<!-- 0:40. O OpenTelemetry era a hipótese de partida, não um candidato entre outros; a comparação serviu para conferi-la. -->

---

# Um dado só conta como enviado depois de gravado

<div class="linha"><div class="caixa"><b>kw</b>grava em kw.db</div><div class="seta">→</div><div class="caixa novo"><b>kw_tele</b>lê, prepara, envia</div><div class="fronteira"></div><div class="caixa"><b>Collector</b>repassa</div><div class="seta">→</div><div class="caixa novo"><b>backend próprio</b>grava e consulta</div></div>

<div class="volta">← sucesso só depois de gravar</div>

- Linha tracejada: fronteira de confiança, entre a máquina do usuário e o servidor
- Sem confirmação, o evento continua pendente
- Reenvio não duplica

<!-- 1:00. R3. O kw grava como já fazia. O kw_tele, em Python só com a biblioteca padrão, é o único que cruza a fronteira. O Collector roda sem fila nem retentativa, para não responder sucesso antes do backend. O backend descarta repetidos. -->

---

# O comando do kw não espera pelo envio

<div class="linha"><div class="caixa">você digita<br><code>kw ...</code></div><div class="seta">→</div><div class="caixa novo"><b>disparador</b>consentiu? é hora?</div><div class="seta">→</div><div class="caixa"><b>o comando segue</b></div></div>
<div class="linha"><div style="flex:1"></div><div class="caixa novo opc" style="flex:1">↓ em segundo plano<br><b>kw_tele</b></div><div style="flex:1"></div></div>

- **É hora:** intervalo vencido ou muitos pendentes, com um tempo mínimo entre tentativas
- Falha de envio vira estado guardado, não erro do comando
- Fila: **uma coluna nova** na tabela de eventos

<!-- 1:00. R4. O disparador roda antes de cada comando, em Bash. Só espera o usuário na pergunta de consentimento, e só com terminal. É a única coluna nova em tabela existente; há também um índice para os pendentes. O disparo exige kw_tele instalado e consentimento. -->

---

# Uma fonte nova muda só o kw

<div class="linha"><div class="caixa"><b>event</b>id, data, hora</div><div class="seta">+</div><div class="caixa"><code>executed</code>já existia</div><div class="seta">+</div><div class="caixa novo"><code>build_modules</code><b>nova</b></div><div class="seta">→</div><div class="caixa">2 registros<br>OTLP</div></div>

| Componente | Por que não muda |
|---|---|
| kw_tele | descobre no esquema as tabelas ligadas ao evento |
| Protocolo e Collector | atributos são pares livres de chave e valor |
| Backend | guarda os atributos num documento JSON |
| Consulta | recebe o nome do atributo como parâmetro |

<!-- 0:55. R2. Cada coluna vira um atributo com o nome de onde veio. Exceção: uma coluna de tempo própria da extensão sai como foi gravada. -->

---

# Nada sai sem opt-in, e o que sai é reduzido antes

<div class="linha"><div class="caixa novo"><b>opt-in</b>o padrão é não enviar</div><div class="caixa"><b>exclusão de campos</b>escolhida pelo usuário</div></div>
<div class="linha"><div class="caixa"><b>granularidade de semana</b>a hora não sai</div><div class="caixa"><b>identificador aleatório</b>da instalação</div></div>

Tudo aplicado **no cliente**, antes do envio

<div class="fim">O registro local do kw é anterior ao trabalho e vem ligado; o opt-in vale para o envio.</div>

<!-- 1:00. R1. O usuário também decide se o histórico vai junto, e pode mudar de ideia. O Collector não filtra; o backend reduz de novo os carimbos de tempo do registro e da chegada, não os atributos. Isso reduz o risco, não é anonimato. -->

---

# A validação roda o caminho inteiro, com dados simulados

<span class="selo">DADOS SIMULADOS</span>

<div class="col"><div>

**Reais**

- kw e kw_tele
- Collector 0.121.0
- backend próprio

</div><div>

**Simulados**

- plano de uso
- data e compilação
- alvo remoto

</div></div>

**30** instalações: 26 aceitam com histórico · 1 só dali em diante · 3 recusam

<!-- 0:35. Um script monta e roda tudo. O uso é simulado: make, ssh, rsync, scp e o relógio são falsos. O que se valida é o caminho, que não depende dos valores. -->

---

# Os quatro requisitos têm evidência

| | Evidência |
|---|---|
| **R1** consentimento | quem recusou não enviou nada |
| **R2** extensibilidade | fonte nova sem código novo fora do kw |
| **R3** entrega | backend parado, nada perdido |
| **R4** comando | mediana de **+1,12 a +3,75 ms** por comando (meta < 5 ms) |

<div class="fim">38 conferências passaram, todas sobre dados simulados.</div>

<!-- 1:00. R1: o campo excluído faltou só em quem excluiu, e sem histórico nada anterior chegou. R3: o backend guardou o que foi marcado como enviado, 998; ao fim, 1010. R4: não quebrar o comando é design (o disparador sempre termina deixando o comando seguir), a validação mede só o custo. Medianas num notebook, um comando, 10 rodadas; base de cerca de 18 ms. No caso do disparo, o kw_tele é um substituto. -->

---

# A fonte nova pode ser cruzada com a que já existia

![w:1150](falha_modulo.svg)

<span class="selo">DADOS SIMULADOS · relação plantada pelo gerador (barras escuras)</span>

<!-- 0:55. Junta a lista de módulos à execução do kw build: 272 execuções com nomes, 51 falhas. A contagem por módulo foi feita fora do sistema, depois da exportação. Mostra o que se pode perguntar, nada sobre o kw. -->

---

# O dado do kw ganha um caminho para fora, extensível e opt-in

<div class="grande">

1. Decide **como** o dado sai, não **qual** dado
2. Uma fonte nova muda **só o kw**
3. A privacidade é aplicada **no cliente**, antes do envio

</div>

**Obrigado!**

<div class="fim">Falta para uso real: segurança, privacidade, piloto, proposta ao kw.</div>

<!-- 0:50. Limites primeiro: sem TLS nem autenticação; clientes podem inventar envios; sem rota de exclusão; LGPD em aberto; risco de religação reduzido, não eliminado; sem piloto; patch não proposto. Depois as três mensagens. -->

---
<!-- _class: reserva -->

# Reidentificação

- Semana e exclusão de campos **reduzem** o risco, sem eliminá-lo
- A atividade no kernel é em boa parte pública e datada
- Um padrão raro de módulos pode ligar uma instalação a uma pessoa
- Suprimir grupos pequenos protegeria pouco
- Que dado vale o risco: decisão de quem pesquisa

---
<!-- _class: reserva -->

# Cliente malicioso

Hoje: envios falsos entram (Sybil, valores inventados), sem limite por remetente

| Saída possível | Custo |
|---|---|
| credencial na coleta | distribuir e revogar; se por instalação, liga envios a alguém |
| limite por origem | uma rede atrás de NAT conta como uma |
| plausibilidade dos valores | definir a faixa de cada campo |
| desvios nos agregados | — |

<!-- Barrar falsas e manter as verdadeiras anônimas puxam em sentidos opostos. -->

---
<!-- _class: reserva -->

# Alternativas, critério a critério

| | C1 | C2 | C3 | C4 | C5 | C6 | C7 | C8 | C9 |
|---|---|---|---|---|---|---|---|---|---|
| **OpenTelemetry** | A | A | A | A | A | R | R | R | A |
| Servidor próprio | R | A | A | A | A | R | R | R | N |
| Pushgateway | R | R | N | R | A | R | N | A | A |
| PostHog | R | A | A | A | R | N | R | R | A |

C1 filtro · C2 extensibilidade · C3 evento · C4 cliente · C5 aberto · C6 custo · C7 entrega · C8 maturidade · C9 reuso

A: atende · R: com ressalva · N: não atende

<div class="fim">Parte das notas é avaliação deste trabalho, sem fonte externa.</div>

---
<!-- _class: reserva -->

# Por que um backend próprio

- O Collector recebe e repassa; não guarda em banco
- A distribuição principal 0.121.0 não traz exportador para banco
- Nenhum exportador para SQLite foi encontrado nessa versão
- O de ClickHouse está só na *contrib*, em beta para logs
- O backend separa, grava, descarta repetidos, confirma e responde consultas

---
<!-- _class: reserva -->

# Precedentes

| | Consentimento | Identificador |
|---|---|---|
| Go | opt-in | nenhum |
| popcon | opt-in | aleatório |
| Homebrew | opt-out, com aviso | nenhum de usuário |
| .NET CLI | opt-out | hash do MAC, entre os dados |
| **kw** | **opt-in** | **aleatório** |

No kw, cada evento sai como um registro; o Go agrega no cliente

---
<!-- _class: reserva -->

# Por que sem SDK, e por que JSON

- No SDK de Python com envio em lote, quem envia não sabe se chegou
- O SDK traria dependências que o cliente evita
- O caminho síncrono do SDK não foi avaliado
- JSON e HTTP estão na biblioteca padrão; gRPC e protobuf, não
- O corpo pode ser lido por quem quiser conferir
- Preço: corpo maior e as regras do JSON do OTLP

---
<!-- _class: reserva -->

# Uso real e adoção

- Nenhum dado real de usuário foi coletado
- Mudanças numa branch do fork, **ainda não propostas** ao projeto
- Falta: atualizar sobre a base atual, dividir em patches, release com versão fixa e checksum
- Falta: um piloto com backend fora das máquinas dos usuários

---
<!-- _class: reserva -->

# Endereço IP

- O **Collector** recebe a conexão, então vê o IP do usuário (ou do NAT/proxy); a configuração não o registra nem o põe nos dados
- O **backend** vê só o IP do Collector; o banco não guarda IP
- O log de acesso do backend registra o IP de **quem consulta**, sem prazo de retenção
- Num uso real, o proxy TLS ou a máquina que hospeda podem registrar IPs: o design não controla isso

---
<!-- _class: reserva -->

# LGPD

- Não se aplica a fins **exclusivamente acadêmicos**, ressalvados os arts. 7º e 11
- Se o uso real se enquadra: **questão em aberto**
- Fora disso, se forem dados pessoais: registro das operações e direito de eliminação dos dados consentidos, com as ressalvas do art. 16 (entre elas, estudo por órgão de pesquisa)
- Hoje não há prazo de retenção nem rota de exclusão
