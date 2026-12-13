# Evidências da Parte 3

Comparação do IMDTravel das tags `BASELINE` e `FAULT-TOLERANT`, com as quatro falhas ligadas
ao mesmo tempo e os mesmos parâmetros. Os comandos e os parâmetros estão no
[README principal](../README.md#parte-3--explicar-e-demonstrar-a-tolerância-a-falhas).

## Por onde começar

1. `saidas/comparacao-20261213-151829.md`: a tabela BASELINE × FAULT-TOLERANT.
2. `saidas/FAULT-TOLERANT-20261213-151712/mecanismos.txt`: um exemplo de cada mecanismo
   agindo, com o `X-Correlation-Id` e o caminho da compra pelos logs.
3. `saidas/<versão>/saida.txt`: tudo o que o script mostrou no terminal.

O resto das pastas é o dado bruto de onde saem esses números.

## Como o script monta cada versão

`comparar-versoes.sh` não edita código para trocar de versão:

- o IMDTravel vem da própria tag (`git archive <TAG> imdtravel`) e é construído numa imagem
  `imdtravel-aval:<tag>`;
- as dependências são sempre as imagens `parte2` do `docker-compose.yml`, as únicas com
  injeção de falhas;
- antes de cada execução tudo é derrubado com o volume (`docker compose down -v`): estoque
  de volta a 20 assentos por par, registro de vendas e fila de bônus vazios. **Isso apaga o
  estado do IMDTravel que estiver rodando na pasta.**

As falhas são intermitentes de propósito: com `p = 1` em todas, nenhuma compra concluiria em
nenhuma das versões. As compras chegam em ritmo fixo, sem esperar as anteriores, para as
duas versões ficarem expostas às falhas pelo mesmo tempo. Se cada compra esperasse a
anterior, a versão tolerante, que falha rápido, terminaria muito antes da outra.

Requer `git`, `docker compose`, `curl`, `jq` e `awk`.

## Execuções

| Execução | BASELINE | FAULT-TOLERANT | Tabela |
|---|---|---|---|
| Principal: uma compra a cada 250 ms | `BASELINE-20261213-151604` | `FAULT-TOLERANT-20261213-151712` | `comparacao-20261213-151829.md` |
| Carga alta: uma compra a cada 20 ms (`INTERVALO_MS=20`), para o limite de compras simultâneas agir | `BASELINE-20261213-153531` | `FAULT-TOLERANT-20261213-153605` | `comparacao-20261213-153636.md` |

Máquina: Linux x86_64, 8 núcleos, 15 GB de RAM.

## Arquivos de cada execução

| Arquivo | Conteúdo |
|---|---|
| `saida.txt` | tudo o que o script mostrou no terminal |
| `mecanismos.txt` | um exemplo de cada mecanismo agindo, com o caminho da compra pelos logs dos quatro serviços |
| `parametros.txt` | parâmetros, commit da tag, variáveis efetivas nos containers, imagens e máquina |
| `resumo.txt`, `resumo.env` | as medidas da tabela comparativa |
| `compras.tsv` | uma linha por compra: correlation id, voo, dia, status, tempo e corpo da resposta |
| `logs.jsonl`, `eventos.txt` | os logs JSON da execução e a contagem dos eventos |
| `status.jsonl` | o `GET /status` lido a cada segundo (só na versão tolerante) |
| `vendas.json`, `vendas-incertas.jsonl` | o `/sales` e as vendas incertas no fim da execução |
