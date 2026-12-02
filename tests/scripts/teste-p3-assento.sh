#!/usr/bin/env bash
#
# teste-p3-assento.sh — P3: uma requisição de compra consome no máximo um assento no
# AirlinesHub, aconteça o que acontecer com as respostas.
#
# Uso:
#   ./teste-p3-assento.sh [compras]      (padrão 4)

set -u
cd "$(dirname "$0")"
. ./comum.sh

EXEC="p3$(date +%s)"
COMPRAS="${1:-4}"

vezes_no_sell() {
    logs_json airlineshub "$2" | jq -s --arg c "$1" \
        '[.[] | select(.cid == $c and .event == "requisicao.recebida" and ((.path // "") | startswith("/sell")))] | length'
}

secao "Teste da P3 (no máximo um assento por compra) — usuário $EXEC"

secao "1. Omissão no POST /sell (janela de 3 s)"
VOO=IMD100; DIA=2026-12-06
sem_falhas
com_falha airlineshub "FAULT_SELL_P=1 FAULT_SELL_TTL_SEC=3"
antes="$(assentos "$VOO" "$DIA")"
inicio="$(agora)"
i=1
while [ "$i" -le "$COMPRAS" ]; do
    r="$(compra "omissao-$i" "${EXEC}-omissao-$i" "$VOO" "$DIA" "$EXEC")"
    linha "compra omissao-$i: status=${r%% *} tempo=${r##* }s"
    i=$((i + 1))
done
linha "esperando a última janela de falha fechar..."
sleep 4
depois="$(assentos "$VOO" "$DIA")"
consumidos=$((antes - depois))
linha "assentos consumidos: $consumidos (estoque $antes → $depois) para $COMPRAS compras"
confere "assentos consumidos não passam do número de compras" "$(menor_que "$consumidos" "$((COMPRAS + 1))")" "true"
i=1
while [ "$i" -le "$COMPRAS" ]; do
    n="$(vezes_no_sell "${EXEC}-omissao-$i" "$inicio")"
    confere "compra omissao-$i chegou ao POST /sell no máximo uma vez ($n)" "$(menor_que "$n" 2)" "true"
    i=$((i + 1))
done

secao "2. Crash no Fidelity (janela de 10 s)"
VOO=IMD200; DIA=2026-12-06
sem_falhas
com_falha fidelity "FAULT_BONUS_P=1 FAULT_BONUS_TTL_SEC=10"
antes="$(assentos "$VOO" "$DIA")"
ok=0
i=1
while [ "$i" -le "$COMPRAS" ]; do
    r="$(compra "crash-$i" "${EXEC}-crash-$i" "$VOO" "$DIA" "$EXEC")"
    linha "compra crash-$i: status=${r%% *} tempo=${r##* }s"
    [ "${r%% *}" = "201" ] && ok=$((ok + 1))
    i=$((i + 1))
done
depois="$(assentos "$VOO" "$DIA")"
consumidos=$((antes - depois))
linha "assentos consumidos: $consumidos (estoque $antes → $depois); compras com 201: $ok"
confere "cada compra confirmada consumiu exatamente um assento" "$consumidos" "$ok"

secao "Restaurando: dependências sem falha"
sem_falhas
resultado
