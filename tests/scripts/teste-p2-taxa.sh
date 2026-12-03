#!/usr/bin/env bash
#
# teste-p2-taxa.sh — P2: nenhuma venda é gravada em /sales nem devolvida ao cliente com
# taxa fora de [5.0, 6.0], não numérica, ou com valor derivado dela.
#
# Uso:
#   ./teste-p2-taxa.sh [compras]      (padrão 6)

set -u
cd "$(dirname "$0")"
. ./comum.sh

EXEC="p2$(date +%s)"
COMPRAS="${1:-6}"
VOO="IMD100"
DIA="2026-12-03"
FALHA="FAULT_CONVERT_P=1 FAULT_CONVERT_TTL_SEC=0"

VALIDA='(.rate|type) == "number" and .rate >= 5 and .rate <= 6
        and (((.valueUSD * .rate * 100 | round) / 100) - .valueBRL | fabs) < 0.011'

compras() {
    local i r st cid
    i=1
    while [ "$i" -le "$COMPRAS" ]; do
        cid="${EXEC}-$1-$i"
        r="$(compra "$1-$i" "$cid" "$VOO" "$DIA" "$EXEC")"
        st="${r%% *}"
        if [ "$st" = "201" ]; then
            linha "compra $1-$i: 201 rate=$(jq -r .rate "$TMP/$1-$i.json") degradations=$(jq -c .degradations "$TMP/$1-$i.json")"
            confere_jq "compra $1-$i: 201 com taxa válida e valor derivado correto" "$VALIDA" "$TMP/$1-$i.json"
        else
            linha "compra $1-$i: $st $(jq -c . "$TMP/$1-$i.json" 2>/dev/null)"
            confere "compra $1-$i: recusada sem devolver valor" "$(jq -r 'has("valueBRL")' "$TMP/$1-$i.json" 2>/dev/null)" "false"
        fi
        i=$((i + 1))
    done
}

confere_sales() {
    curl -s "$IMDTRAVEL/sales" | jq -c --arg u "$EXEC" '[.[] | select(.user == $u)]' > "$TMP/sales.json"
    linha "vendas gravadas em /sales para $EXEC: $(jq length "$TMP/sales.json")"
    confere_jq "nenhuma venda em /sales com taxa fora de [5, 6]" \
        'all(.[]; (.valueBRL / .valueUSD) >= 4.99 and (.valueBRL / .valueUSD) <= 6.01)' "$TMP/sales.json"
}

atingidas() {
    logs_json exchange "$2" | jq -s --arg p "${EXEC}-$1-" \
        '[.[] | select(.event == "falha.corrupcao" and ((.cid // "") | startswith($p)))] | length'
}

secao "Teste da P2 (nenhum valor inválido) — usuário $EXEC, $COMPRAS compras por caso"

secao "1. Resposta no GET /convert, cache vazio"
sem_falhas
com_falha exchange "$FALHA"
inicio="$(agora)"
compras "frio"
linha "compras atingidas pela taxa errada (log do Exchange): $(atingidas frio "$inicio") de $COMPRAS"
confere_sales

secao "2. Resposta no GET /convert, com uma taxa válida no cache"
sem_falhas
r="$(compra "aquece" "${EXEC}-aquece" "$VOO" "$DIA" "$EXEC")"
linha "compra sem falha: ${r%% *} rate=$(jq -r .rate "$TMP/aquece.json")"
env $FALHA docker compose up -d --no-deps --force-recreate --wait exchange >/dev/null 2>&1
inicio="$(agora)"
compras "quente"
linha "compras atingidas pela taxa errada (log do Exchange): $(atingidas quente "$inicio") de $COMPRAS"
confere_sales

secao "Restaurando: dependências sem falha"
sem_falhas
resultado
