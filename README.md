# IMDTravel — Tolerância a Falhas

Projeto da disciplina de Tolerância a Falhas do DIMAp/UFRN: um sistema didático de venda de passagens aéreas, construído para ser derrubado de propósito e medido.

O projeto tem duas partes, cada uma marcada com uma tag:

- **Parte 1 — tag `BASELINE`:** a versão básica do sistema, instrumentada para ser observada e **sem nenhum mecanismo de tolerância a falhas**. As seções abaixo, até [Testes realizados](#testes-realizados), descrevem essa versão.
- **Parte 2 — tag `FAULT-TOLERANT`:** as dependências passam a falhar de propósito e o IMDTravel ganha as estratégias de tolerância a falhas. Veja [Parte 2 — Tolerância a falhas](#parte-2--tolerância-a-falhas).

## Equipe

| Membro | Responsabilidade |
|---|---|
| Ádisson Téjo | Estrutura inicial do projeto, Exchange e Fidelity |
| Ana Carolina | AirlinesHub |
| Gabriel Ribeiro Barbosa da Silva | IMDTravel e testes |

## Linguagem e framework

- **Java 17**
- **Spring Boot 4.1.2** (Spring Web MVC; `RestClient` nas chamadas do IMDTravel às dependências)
- **Maven** para o build (cada serviço tem seu `pom.xml` e o Maven Wrapper)
- **Docker** e **Docker Compose** para executar os quatro serviços

Escolhemos Java com Spring Boot por ser uma stack conhecida pela equipe, com servidor HTTP embutido, injeção de dependência e serialização JSON prontas, o que deixa o código de cada serviço focado no comportamento pedido. Cada serviço é um projeto Spring Boot independente, empacotado em uma imagem Docker própria com build em dois estágios (Maven → JRE).

## O sistema

O cliente pede uma compra ao IMDTravel, que faz quatro chamadas síncronas, em ordem obrigatória, a três serviços de dependência:

```
cliente ──POST /buyTicket──▶ IMDTravel ──1. GET  /flight ──▶ AirlinesHub   preço e assentos
                                │      ──2. GET  /convert──▶ Exchange      taxa de câmbio
                                │      ──3. POST /sell   ──▶ AirlinesHub   consome o assento
                                │      ──4. POST /bonus  ──▶ Fidelity      credita os pontos
                                ▼
                     registro local de vendas (GET /sales)
```

| Serviço | Papel | Endpoints |
|---|---|---|
| **IMDTravel** | Orquestrador: recebe a compra, faz as quatro chamadas e registra a venda. Única porta exposta ao hospedeiro (`8080`). | `POST /buyTicket`, `GET /sales`, `GET /health` |
| **AirlinesHub** | Mantém o estoque de assentos por voo e dia. | `GET /flight`, `POST /sell`, `GET /health` |
| **Exchange** | Fornece a taxa de câmbio, que varia devagar ao longo do tempo. | `GET /convert`, `GET /health` |
| **Fidelity** | Acumula pontos de fidelidade por usuário. | `POST /bonus`, `GET /points`, `GET /health` |

### Regras de negócio

- **Valor em reais** = preço em dólar × taxa de câmbio (2 casas decimais).
- **Bônus** = parte inteira do preço em dólar.
- **AirlinesHub:** o preço é determinístico (sempre o mesmo para o mesmo voo); `POST /sell` leva de 300 a 900 ms, sorteados por requisição; o decremento do estoque é atômico (`AtomicInteger` com `compareAndSet`), então o estoque nunca fica negativo e o último assento não é vendido duas vezes.
- **Exchange:** a taxa começa em 5,50 e, a cada 10 segundos, varia até ±0,3%, sempre dentro da faixa de 5,00 a 6,00. Entre duas atualizações, todas as chamadas devolvem o mesmo valor e o mesmo `asOf`.
- **IMDTravel:** grava cada compra concluída em `sales.jsonl`, no volume nomeado `imdtravel-sales`, com `correlationId`, `transactionId`, voo, dia, usuário, valores e instante. Cada venda incerta vai para `uncertain-sales.jsonl`, no mesmo volume, com `correlationId`, voo, dia, usuário e instante.

### Respostas do `POST /buyTicket`

| Situação | Status | Corpo |
|---|---|---|
| Compra concluída | `201` | `{ transactionId, flight, day, user, valueUSD, valueBRL, rate, rateAsOf, bonus }` |
| Voo ou dia inexistente | `404` | `{ "error": "not-found" }` |
| Voo esgotado | `409` | `{ "error": "sold-out" }` |
| Pedido inválido | `400` | `{ "error": "invalid-request" }` |
| Falha de qualquer dependência | `500` | `{ "error": "dependency-failure" }` |

### Sem tolerância a falhas (requisito)

Conforme a especificação, esta versão **não** tem timeout configurado nas chamadas de saída (usa o padrão do `RestClient`), retry, fallback, cache, fila nem limite de requisições simultâneas. Qualquer falha de dependência vira `500`. A chamada ao Fidelity está no caminho crítico: se ela falhar, a compra falha, mesmo depois de o assento já ter sido consumido no AirlinesHub.

## Catálogo de voos

O catálogo do AirlinesHub é montado em memória a cada subida do container, a partir das variáveis de ambiente do `docker-compose.yml`:

```yaml
CATALOG_FLIGHTS: "IMD100,IMD200,IMD300"
CATALOG_BASE_PRICES: "350.50,420.50,510.50"
CATALOG_START_DATE: "2026-12-01"
CATALOG_DAYS: "7"
CATALOG_SEATS: "20"
```

| Voo | Preço (USD) | Bônus | Dias | Assentos por dia |
|---|---|---|---|---|
| `IMD100` | 350.50 | 350 | 2026-12-01 a 2026-12-07 | 20 |
| `IMD200` | 420.50 | 420 | 2026-12-01 a 2026-12-07 | 20 |
| `IMD300` | 510.50 | 510 | 2026-12-01 a 2026-12-07 | 20 |

São 3 voos × 7 dias = **21 pares (voo, dia)**, com 20 assentos cada (420 no total). Como o estoque fica em memória, reiniciar o container do AirlinesHub devolve todos os assentos.

A taxa inicial do Exchange também vem do compose: `INITIAL_EXCHANGE_RATE: "5.50"`.

## Instrumentação

- **Correlação:** o IMDTravel lê o `X-Correlation-Id` do cliente (ou gera um UUID, se não vier), devolve esse valor no cabeçalho da resposta e o propaga nas quatro chamadas.
- **Log estruturado:** cada serviço escreve um objeto JSON por linha na saída padrão, com `ts`, `svc`, `cid`, `event` e `ms`. Os logs internos do Spring também saem em JSON (sem banner), então nenhuma linha é texto livre. O campo `ts` está em **UTC** (horário de Brasília + 3 h). Exemplo:
  ```json
  {"ts":"2026-11-24T00:19:09.913Z","svc":"airlineshub","cid":"evidencia-1","event":"venda.processada","ms":329,"flight":"IMD200","day":"2026-12-03","delayMs":329,"result":"SOLD","transactionId":"72c68ed1-...","seatsRemaining":19}
  ```
  Para seguir uma compra pelos serviços: `docker logs <serviço> | grep '"cid":"<id>"'`.
- **Sinal de vida:** `GET /health` nos quatro serviços, devolvendo `{ status, uptimeS }` e o resultado da verificação feita. Cada serviço verifica algo de verdade e responde `503` quando a verificação falha:

  | Serviço | O que o `/health` verifica |
  |---|---|
  | IMDTravel | O diretório de vendas (volume) aceita escrita. |
  | AirlinesHub | O catálogo tem todos os pares (voo, dia) esperados e nenhum estoque está negativo. |
  | Exchange | A taxa está entre 5,00 e 6,00 e foi atualizada há no máximo 30 s (o agendador está vivo). |
  | Fidelity | O armazenamento de pontos aceita escrita, leitura e remoção. |

## Como executar

Requisitos: Docker com Docker Compose.

```bash
docker compose up -d --build --wait   # sobe os quatro serviços e espera ficarem saudáveis
docker compose ps                     # estado e saúde dos containers
docker compose down                   # para tudo
docker compose down -v                # para tudo e apaga o registro de vendas
```

Exemplo de compra:

```bash
curl -i -X POST localhost:8080/buyTicket \
  -H 'Content-Type: application/json' \
  -H 'X-Correlation-Id: minha-compra-1' \
  -d '{"flight":"IMD100","day":"2026-12-01","user":"ana"}'

curl localhost:8080/sales
```

Os outros serviços não têm porta exposta. Para consultá-los, use `docker exec`:

```bash
docker exec airlineshub curl -s "localhost:8080/flight?flight=IMD100&day=2026-12-01"
docker exec exchange    curl -s localhost:8080/convert
docker exec fidelity    curl -s "localhost:8080/points?user=ana"
```

## Testes realizados

### Testes automatizados — `tests/scripts/testes.sh`

O script faz requisições reais ao `POST /buyTicket` e ao `GET /sales` e confere os resultados contra o estoque do AirlinesHub e os pontos do Fidelity. Requer `docker compose`, `curl` e `jq`.

```bash
tests/scripts/testes.sh                 # testa o sistema que já está no ar
tests/scripts/testes.sh --reiniciar     # derruba tudo, apaga o volume e sobe do zero antes
tests/scripts/testes.sh --com-falhas    # inclui o teste com o Fidelity parado (leva minutos)
```

| Seção | O que verifica |
|---|---|
| 1. `/health` | Os quatro serviços respondem `status: ok` com `uptimeS` numérico. |
| 2. Compra bem-sucedida | `201`; resposta com os 9 campos; `valueBRL = valueUSD × rate`; `bonus` = parte inteira do preço; taxa entre 5,00 e 6,00; o `X-Correlation-Id` devolvido é o enviado; o estoque baixa exatamente 1; `/sales` ganha exatamente 1 linha com o `cid`; o Fidelity credita o bônus com o mesmo `cid`. |
| 3. `cid` gerado | Sem `X-Correlation-Id`, o IMDTravel gera um, devolve no cabeçalho e grava em `/sales`. |
| 4. Determinismo | O mesmo par (voo, dia) sempre tem o mesmo preço, e duas leituras com o mesmo `asOf` têm a mesma taxa. |
| 5. Pedidos inválidos | Voo ou dia inexistente → `404`; campo ausente, usuário vazio ou JSON malformado → `400`; nenhum deles consome assento nem gera venda. |
| 6. Concorrência | 25 compras simultâneas para 20 assentos: exatamente 20 × `201` e 5 × `409`, estoque final 0 e 20 linhas novas em `/sales`; quem recebeu `409` não ganhou bônus. |
| 7. Fidelity parado (`--com-falhas`) | A compra devolve `500`, o assento é consumido mesmo assim e nenhuma venda é registrada. |

Os arquivos de evidência foram gerados pela linha de comando, salvando a saída do script. No Windows (PowerShell, com Git Bash):

```powershell
& "C:\Program Files\Git\bin\bash.exe" -c 'tests/scripts/testes.sh 2>&1 | tee tests/evidence/testes.txt'
```

Em Linux ou macOS:

```bash
tests/scripts/testes.sh 2>&1 | tee tests/evidence/testes.txt
```

### Testes manuais

Os itens que o script não cobre foram verificados manualmente, de forma isolada (sem um fluxo de ponta a ponta). Os arquivos começam com `manual`:

| Arquivo | O que mostra |
|---|---|
| `manual-compra.txt` | Uma compra com `X-Correlation-Id: evidencia-1`, com cabeçalhos e corpo da resposta `201`. |
| `manual-logs-cid.txt` | As linhas de log JSON dessa compra nos quatro serviços, filtradas pelo `cid` e ordenadas por horário: `/buyTicket` → `/flight` → `/convert` → `/sell` → `/bonus`. |
| `manual-health.txt` | A resposta do `/health` dos quatro serviços. |
| `manual-cambio.txt` | Duas leituras do `/convert` com 10 s de intervalo, mostrando a taxa e o `asOf` mudando. |

### Evidências (`tests/evidence/`)

| Arquivo | Execução | Resultado |
|---|---|---|
| `testes.txt` | `testes.sh` com o sistema no ar | 40 passaram, 0 falharam |
| `testes-reiniciar.txt` | `testes.sh --reiniciar` | 40 passaram, 0 falharam |
| `testes-com-falhas.txt` | `testes.sh --com-falhas` | 43 passaram, 0 falharam |
| `manual-*.txt` | testes manuais | ver tabela acima |

---

# Parte 2 — Tolerância a falhas

Na Parte 2, os três serviços de dependência são as imagens publicadas com a tag `parte2`, que trazem um modelo de falhas ligado por variáveis de ambiente (veja a documentação de injeção de falhas do professor). **Só o IMDTravel muda.** Cada serviço continua sendo um único container, e nenhuma dependência é alterada.

| Chamada | Falha injetada | O que o IMDTravel vê |
|---|---|---|
| `GET /flight` | Tempo | A resposta certa, só no fim da janela de falha |
| `GET /convert` | Resposta | 200 com `rate` zero, negativo, absurdo ou não numérico |
| `POST /sell` | Omissão | A venda acontece, mas nenhum byte volta |
| `POST /bonus` | Crash | Conexão recusada: o Fidelity fica fora do ar até o fim da janela |

## Como subir

```bash
docker compose up -d --build --wait   # sobe os quatro serviços, sem nenhuma falha ligada
```

Todas as variáveis `FAULT_*` têm padrão `0` no `docker-compose.yml`. Para ligar uma falha, recria-se o container da dependência com a variável e reinicia-se o IMDTravel:

```bash
FAULT_BONUS_P=1 FAULT_BONUS_TTL_SEC=10 docker compose up -d --wait fidelity
docker compose restart imdtravel
```

## Respostas do `POST /buyTicket`

Os campos da Parte 1 continuam. A resposta de uma compra concluída ganha dois campos:

- `degraded`: `true` quando a compra foi concluída em alguma condição degradada;
- `degradations`: a lista do que foi degradado.

| Situação | Status | Corpo |
|---|---|---|
| Compra concluída | `201` | campos da Parte 1 + `degraded` e `degradations` |
| Venda incerta (sem resposta do `POST /sell`) | `200` | campos da Parte 1 com `transactionId: null` e `bonus: 0`, `degraded: true` e `sale-unknown` em `degradations` |
| Voo ou dia inexistente | `404` | `{ "error": "not-found" }` |
| Voo esgotado | `409` | `{ "error": "sold-out" }` |
| Pedido inválido | `400` | `{ "error": "invalid-request" }` |
| Taxa inválida e sem taxa válida em cache | `503` | `{ "error": "invalid-rate" }` |
| Circuito de uma dependência aberto, sem fallback | `503` + `Retry-After` | `{ "error": "dependency-circuit-open" }` |
| Limite de compras simultâneas atingido | `503` + `Retry-After` | `{ "error": "too-many-requests" }` |
| Fila de bônus cheia (recusada antes de vender) | `503` + `Retry-After` | `{ "error": "bonus-queue-full" }` |
| Prazo total esgotado | `504` | `{ "error": "deadline-exceeded" }` |
| Outra falha de dependência | `500` | `{ "error": "dependency-failure" }` |

### Valores de `degradations`

| Valor | Quando aparece | O que significa |
|---|---|---|
| `flight-cached` | O `GET /flight` falhou ou estourou o timeout | O preço veio do cache, com idade de no máximo `FLIGHT_CACHE_MAX_AGE_MS` |
| `rate-cached` | O `GET /convert` falhou, estourou o timeout ou trouxe taxa inválida | A taxa veio do cache, com idade de no máximo `RATE_CACHE_MAX_AGE_MS` |
| `bonus-pending` | O `POST /bonus` falhou durante a compra | O bônus foi para a fila persistente e será creditado quando o Fidelity voltar |
| `sale-unknown` | O `POST /sell` não respondeu a tempo | Não dá para saber se a venda aconteceu. Ela não entra em `sales.jsonl` e fica registrada em `uncertain-sales.jsonl`, no mesmo volume, para conferência posterior |

### `GET /status`

Mostra o estado interno das estratégias:

```json
{
  "breakers": { "airlineshub-flight": "CLOSED", "airlineshub-sell": "CLOSED", "exchange": "CLOSED", "fidelity": "OPEN" },
  "cacheAgesMs": { "rate": 1200, "flight:IMD100:2026-12-04": 5400 },
  "inFlight": 0,
  "availableSlots": 20,
  "bonusQueueSize": 3
}
```

## Estratégias adotadas

Os números entre parênteses são os dos padrões em *Patterns for Fault Tolerant Software* (HANMER, 2007).

| Estratégia | Padrão do catálogo | Como funciona no IMDTravel |
|---|---|---|
| Prazo total | Limit Retries (35) | Cada compra tem um prazo de `BUY_DEADLINE_MS`. Cada chamada usa como timeout o menor valor entre o seu limite nominal e o tempo que resta. O `POST /sell` só começa se o tempo restante couber o timeout inteiro dele |
| Venda nunca repetida | — | O `POST /sell` não tem idempotência, então nunca é repetido. Sem resposta, a compra é declarada incerta |
| Validação da taxa | Error Containment Barrier (13) | A taxa só é usada se for numérica e estiver em [5,0 ; 6,0] |
| Cache do último valor válido | Data Reset (41), Marked Data (56) | A última taxa válida e o preço de cada par (voo, dia) ficam em cache, com idade máxima declarada. Cada uso é marcado em `degradations` |
| Circuit breaker por dependência | Quarantine (28) | Um circuito para cada chamada (`/flight`, `/sell`, `/convert`, `/bonus`). Só erro de rede, timeout, 5xx ou taxa inválida contam como falha; 404 e 409 não. Depois de `BREAKER_FAILURE_THRESHOLD` falhas seguidas, o circuito abre por `BREAKER_OPEN_MS` e as chamadas falham na hora. Passado esse tempo, uma chamada de teste decide se ele fecha de novo |
| Limite de compras simultâneas | Shed Load (49), Protective Automatic Controls (48) | Até `MAX_IN_FLIGHT` compras ao mesmo tempo. Acima disso, `503` com `Retry-After` |
| Fila de bônus persistente | Deferrable Work (43), Queue for Resources (46), Checkpoint (37) | Se o bônus falhar durante a compra, ele vai para uma fila gravada no volume e a compra responde `201` com `bonus-pending`. Um worker em segundo plano reenvia os pendentes e só os tira da fila depois do `201` do Fidelity |

### Decisões sobre a fila de bônus

- **Tentativa imediata, fila só em caso de falha.** A compra tenta creditar o bônus na hora, dentro do prazo. Só se essa tentativa falhar o bônus vai para a fila. Assim, com o Fidelity saudável, a compra não sai degradada, e a compra e o worker nunca mandam o mesmo bônus.
- **Reenvio em qualquer falha.** O worker mantém o bônus na fila diante de qualquer falha (conexão recusada, timeout, circuito aberto). No modelo de falhas do Fidelity (Crash), uma requisição sem resposta nunca credita o bônus, então reenviar não duplica.
- **Fila cheia recusa a compra antes de vender.** Cada compra reserva uma vaga na fila antes do `POST /sell`. Se não houver vaga, a compra é recusada com `503` antes de consumir assento. Assim, nenhuma venda confirmada fica sem lugar para o bônus.
- **Persistência.** A fila fica em `bonus-queue.json`, no mesmo volume do registro de vendas. Cada mudança grava num arquivo temporário e o renomeia por cima do original (troca atômica), então o arquivo nunca fica pela metade. Ao subir, o IMDTravel recarrega os bônus pendentes.
- **Venda incerta não gera bônus.** Quando a resposta do `POST /sell` se perde, nenhum bônus é enfileirado. O bônus só é devido por venda confirmada (`201`), coerente com a P4. Limitação: se a venda incerta tiver de fato acontecido, o bônus correspondente não é creditado automaticamente.
- **Limitação conhecida.** Se o IMDTravel cair entre receber o `201` do Fidelity e tirar o bônus da fila, esse bônus é reenviado ao subir de novo. A janela é de milissegundos.

## Parâmetros

Todos ficam no `docker-compose.yml`, com valor padrão, e podem ser mudados por variável de ambiente.

| Variável | Valor | Justificativa |
|---|---|---|
| `BUY_DEADLINE_MS` | 4500 | A P1 exige resposta em até 5000 ms. Os 500 ms de folga cobrem a espera por uma vaga, o processamento local e a rede até o cliente |
| `CONNECT_TIMEOUT_MS` | 300 | Na rede interna do Docker, uma conexão abre em poucos milissegundos, e uma recusa (Crash) chega na hora. 300 ms só limitam o caso de um container pausado |
| `FLIGHT_TIMEOUT_MS` | 800 | O `GET /flight` normal leva dezenas de milissegundos. Sob Tempo, ele só responde no fim da janela, então esperar mais não adianta: melhor usar o preço em cache |
| `CONVERT_TIMEOUT_MS` | 500 | O `GET /convert` normal leva cerca de 30 ms |
| `SELL_TIMEOUT_MS` | 1200 | O `POST /sell` leva de 300 a 900 ms. Os 300 ms a mais evitam declarar incerta uma venda que só estava lenta |
| `BONUS_TIMEOUT_MS` | 500 | O `POST /bonus` normal leva cerca de 80 ms. Se falhar, o bônus vai para a fila, então não vale gastar o prazo da compra esperando |
| — | — | A soma dos quatro timeouts (800 + 500 + 1200 + 500 = 3000 ms) cabe no prazo total de 4500 ms |
| `RATE_CACHE_MAX_AGE_MS` | 30000 | A taxa varia no máximo 0,3% a cada 10 s, então em 30 s a taxa em cache difere da real em no máximo cerca de 0,9% |
| `FLIGHT_CACHE_MAX_AGE_MS` | 300000 | O preço de um par (voo, dia) é determinístico e nunca muda. O limite existe só para que a idade do dado seja sempre declarada e limitada |
| `BREAKER_FAILURE_THRESHOLD` | 3 | Uma falha isolada não abre o circuito, mas três seguidas indicam uma dependência em falha persistente |
| `BREAKER_OPEN_MS` | 5000 | Da ordem das janelas de falha injetadas (3 a 10 s): tempo para a dependência se recuperar sem receber carga, e curto o bastante para voltar ao normal logo |
| `MAX_IN_FLIGHT` | 20 | Limita as threads presas em dependências lentas, para o IMDTravel continuar respondendo dentro do prazo |
| `BONUS_QUEUE_MAX` | 1000 | Muito acima do que uma queda do Fidelity acumula nos testes (uma janela de 10 s com 20 compras simultâneas gera algumas centenas de bônus, no máximo). O limite só impede que o arquivo cresça sem fim numa queda longa |
| `BONUS_RETRY_MS` | 1000 | Intervalo entre as rodadas do worker. O bônus é creditado cerca de 1 s depois de o Fidelity voltar, e o circuit breaker espaça as tentativas enquanto ele está fora |

## Rastreabilidade

| Propriedade | Estratégia adotada (padrão do catálogo) | Onde está no código | Teste que demonstra |
|---|---|---|---|
| **P1** Prazo total | Prazo total e timeouts por chamada (Limit Retries, 35) | `Deadline.java`, `RestClientFactory.java`, clientes `*Client.java` | `tests/scripts/teste-p1-prazo.sh` |
| **P2** Nenhum valor inválido | Validação da taxa (Error Containment Barrier, 13) | `ExchangeClient.validateRate` | `tests/scripts/teste-p2-taxa.sh` |
| **P3** No máximo um assento por compra | `POST /sell` nunca repetido | `AirlinesHubClient.sell` | `tests/scripts/teste-p3-assento.sh` |
| **P4** Resposta honesta | Venda incerta declarada; `degraded` e `degradations` | `AirlinesHubClient.sell`, `IMDTravelController.executePurchase` | `tests/scripts/teste-p4-honesta.sh` |
| **P5** O Fidelity não é essencial | Fila de bônus persistente com worker (Deferrable Work, 43; Queue for Resources, 46; Checkpoint, 37) | `BonusQueue.java`, `BonusWorker.java`, `IMDTravelController.creditBonusNow` | `tests/scripts/teste-p5-bonus.sh` |
| **P6** Compra possível sob Tempo e Resposta | Cache do último valor válido (Data Reset, 41; Marked Data, 56) | `FallbackCache.java`, `AirlinesHubClient.flight`, `ExchangeClient.convert` | `tests/scripts/teste-p6-cache.sh` |
| **P7** Falha rápida e volta sozinha | Circuit breaker por dependência (Quarantine, 28); limite de compras simultâneas (Shed Load, 49; Protective Automatic Controls, 48) | `DependencyCircuitBreaker.java`, `IMDTravelController.buyTicket` | `tests/scripts/teste-p7-breaker.sh` |

## Testes da Parte 2

Requerem `docker compose`, `curl` e `jq`, com o sistema no ar. Cada script liga e desliga as falhas sozinho.

```bash
tests/scripts/testes-parte2.sh         # todos, de P1 a P7, com um resumo no fim (~10 min)
tests/scripts/testes-parte2.sh p4 p7   # só os indicados
tests/scripts/teste-p1-prazo.sh        # um teste sozinho
bash tests/scripts/cenario.sh crash    # observa um cenário (normal | tempo | omissao | resposta | crash)
```

As funções comuns aos testes ficam em `tests/scripts/comum.sh`.

| Script | O que verifica |
|---|---|
| `teste-p1-prazo.sh` | Toda compra responde em menos de 5 s com Tempo no `/flight`, com Omissão no `/sell`, com cada dependência pausada (`docker compose pause`) e com 10 compras simultâneas, com e sem Tempo no `/flight` |
| `teste-p2-taxa.sh` | Com toda taxa do `/convert` errada: com o cache vazio, nenhuma compra sai `201` nem devolve valor; com uma taxa válida em cache, as compras saem `201` com taxa em [5, 6] e `valueBRL = valueUSD × rate`. Nenhuma venda do teste em `/sales` tem taxa fora da faixa |
| `teste-p3-assento.sh` | Com Omissão no `/sell`, cada compra chega ao `/sell` no máximo uma vez (log do AirlinesHub) e os assentos consumidos não passam do número de compras. Com o Fidelity em Crash, cada compra confirmada consome exatamente um assento |
| `teste-p4-honesta.sh` | Sem falha: `201`, `degraded=false` e `/sell` confirmado no log. Com Omissão no `/sell`: nunca `201`, e sim `200` com `degraded=true`. Com o Fidelity em Crash: `201` com `degraded=true`, `degradations` não vazia e `/sell` confirmado |
| `teste-p5-bonus.sh` | Com o Fidelity em Crash, as compras respondem `201` em menos de 5 s, com `bonus-pending`. Os bônus ficam na fila e sobrevivem a um reinício do IMDTravel. Quando o Fidelity volta, a fila esvazia sozinha e cada compra recebe exatamente um bônus, sem repetição depois |
| `teste-p7-breaker.sh` | Com o AirlinesHub pausado, o circuito abre e as últimas compras respondem em menos de 0,3 s; depois do unpause, sem reiniciar nada, a compra volta a sair `201` sem degradação e o circuito fecha. Com toda taxa do `/convert` errada, o circuito do Exchange abre e o `/convert` deixa de receber uma chamada por compra |
| `teste-p6-cache.sh` | Uma compra sem falha guarda a taxa e o preço no cache. Com a falha ligada (sem reiniciar o IMDTravel), a compra seguinte responde `201` com `rate-cached` ou `flight-cached`, usa o mesmo valor da anterior, fica em menos de 5 s, e o log da dependência confirma que a falha atingiu aquela compra |

### Evidências da Parte 2 (`tests/evidence/`)

| Arquivo | Execução |
|---|---|
| `parte2-baseline-*.txt` | `cenario.sh` nos cinco cenários, com o IMDTravel da tag `BASELINE`: o estrago antes da tolerância |
| `parte2-ft-*.txt` | `cenario.sh` nos mesmos cenários, com o IMDTravel tolerante a falhas |

# Parte 3 — Explicar e demonstrar a tolerância a falhas

- **Relatório:** [Acessar relatório em PDF](https://drive.google.com/file/d/13KjrC-QM2VulO1blDWjkVyqErIhPYslS/view?usp=sharing)
- **Vídeo:** [Assistir ao vídeo](https://drive.google.com/file/d/1BAM8W66CIc5eUifyQQpW7w9lmZbKHLEZ/view?usp=sharing)
- **Evidências:** [`evidencias/`](evidencias/README.md): o script, as saídas das execuções e como lê-las.

## Como rodar

O mesmo script roda as duas versões, com as quatro falhas ligadas e os mesmos parâmetros.
Para trocar de versão, só muda a tag.

```
evidencias/comparar-versoes.sh preparar                # constrói o IMDTravel das duas tags
evidencias/comparar-versoes.sh rodar BASELINE          # uma execução contra uma tag
evidencias/comparar-versoes.sh rodar FAULT-TOLERANT
evidencias/comparar-versoes.sh ambas                   # as duas e a tabela comparativa
evidencias/comparar-versoes.sh tabela <dir> <dir>      # só a tabela, de execuções já feitas
```

**Cuidado:** cada execução começa com `docker compose down -v`, que apaga o estado do
IMDTravel que estiver rodando nesta pasta.

## Parâmetros usados

| Parâmetro | Valor | Variável |
|---|---|---|
| Compras por execução | 150, espalhadas pelos 21 pares (voo, dia) | `COMPRAS` |
| Chegada | uma compra a cada 250 ms, sem esperar as anteriores | `INTERVALO_MS` |
| Espera máxima do cliente | 60 s | `MAX_TIME` |
| Prazo total contado | 5000 ms (P1) | `PRAZO_MS` |
| Tempo no `GET /flight` | p = 0,05, ttlSec = 2 | `FAULT_FLIGHT_P`, `FAULT_FLIGHT_TTL_SEC` |
| Omissão no `POST /sell` | p = 0,05, ttlSec = 2 | `FAULT_SELL_P`, `FAULT_SELL_TTL_SEC` |
| Resposta no `GET /convert` | p = 0,15, ttlSec = 0 | `FAULT_CONVERT_P`, `FAULT_CONVERT_TTL_SEC` |
| Crash no `POST /bonus` | p = 0,05, ttlSec = 3 | `FAULT_BONUS_P`, `FAULT_BONUS_TTL_SEC` |

Esses são os padrões do script. Para mudar, passe a variável na frente do comando, por
exemplo `INTERVALO_MS=20 evidencias/comparar-versoes.sh ambas`.
