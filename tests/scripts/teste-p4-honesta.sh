#!/usr/bin/env bash
#
# teste-p4-honesta.sh — P4: 201 só quando a venda foi confirmada pelo AirlinesHub. Quando o
# IMDTravel não puder saber se a venda aconteceu, a resposta é 200. Compra concluída em
# condição degradada declara a degradação (campos degraded e degradations).
#
# Uso:
#   ./teste-p4-honesta.sh

set -u
cd "$(dirname "$0")"
. ./comum.sh

EXEC="p4$(date +%s)"
VOO="IMD300"
DIA="2026-12-07"

sell_confirmado() {
    logs_json airlineshub "$2" | jq -s --arg c "$1" \
        'any(.[]; .cid == $c and .event == "resposta.enviada" and ((.path // "") | startswith("/sell")) and .status == 201)'
}

secao "Teste da P4 (resposta honesta) — usuário $EXEC"

secao "1. Sem falha"
sem_falhas
inicio="$(agora)"
r="$(compra normal "${EXEC}-normal" "$VOO" "$DIA" "$EXEC")"
linha "status=${r%% *} corpo=$(jq -c '{transactionId, degraded, degradations}' "$TMP/normal.json" 2>/dev/null)"
confere "compra sem falha responde 201" "${r%% *}" "201"
confere_jq "compra sem falha tem transactionId e degraded=false" \
    '(.transactionId | type) == "string" and .degraded == false and .degradations == []' "$TMP/normal.json"
confere "o AirlinesHub confirmou o /sell com 201" "$(sell_confirmado "${EXEC}-normal" "$inicio")" "true"

secao "2. Omissão no POST /sell (janela de 3 s)"
com_falha airlineshub "FAULT_SELL_P=1 FAULT_SELL_TTL_SEC=3"
r="$(compra incerta "${EXEC}-incerta" "$VOO" "$DIA" "$EXEC")"
linha "status=${r%% *} tempo=${r##* }s corpo=$(jq -c . "$TMP/incerta.json" 2>/dev/null)"
confere "venda incerta nunca responde 201" "$([ "${r%% *}" != "201" ] && echo true || echo false)" "true"
confere "venda incerta responde 200" "${r%% *}" "200"
confere_jq "venda incerta declara degraded=true e a degradação" \
    '.degraded == true and ((.degradations // []) | length) > 0' "$TMP/incerta.json"

secao "3. Crash no Fidelity (janela de 10 s)"
sem_falhas
com_falha fidelity "FAULT_BONUS_P=1 FAULT_BONUS_TTL_SEC=10"
inicio="$(agora)"
r="$(compra degradada "${EXEC}-degradada" "$VOO" "$DIA" "$EXEC")"
linha "status=${r%% *} corpo=$(jq -c '{transactionId, degraded, degradations}' "$TMP/degradada.json" 2>/dev/null)"
confere "compra com o Fidelity fora responde 201" "${r%% *}" "201"
confere_jq "compra degradada declara degraded=true e degradations não vazia" \
    '.degraded == true and ((.degradations // []) | length) > 0' "$TMP/degradada.json"
confere "o AirlinesHub confirmou o /sell com 201" "$(sell_confirmado "${EXEC}-degradada" "$inicio")" "true"

secao "Restaurando: dependências sem falha"
sem_falhas
resultado
