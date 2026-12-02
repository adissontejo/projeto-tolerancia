#!/usr/bin/env bash
#
# teste-p7-breaker.sh — P7: com uma dependência falhando de forma persistente, as compras
# afetadas respondem bem antes do prazo total e o IMDTravel deixa de sobrecarregar a
# dependência. Quando ela volta, o sistema volta ao normal sem intervenção.
#
# Uso:
#   ./teste-p7-breaker.sh [compras]      (padrão 8)

set -u
cd "$(dirname "$0")"
. ./comum.sh

EXEC="p7$(date +%s)"
COMPRAS="${1:-8}"
RAPIDA=0.3

breaker() { status_imd | jq -r --arg b "$1" '.breakers[$b]'; }

secao "Teste da P7 (falha rápida e volta sozinha) — usuário $EXEC, $COMPRAS compras por caso"

secao "1. AirlinesHub pausado"
sem_falhas
ABERTO_MS="$(docker compose exec -T imdtravel printenv BREAKER_OPEN_MS < /dev/null | tr -d '\r')"
ABERTO_MS="${ABERTO_MS:-5000}"
docker compose pause airlineshub >/dev/null 2>&1
i=1
while [ "$i" -le "$COMPRAS" ]; do
    r="$(compra "pausa-$i" "${EXEC}-pausa-$i" IMD100 2026-12-07 "$EXEC")"
    echo "$r" > "$TMP/pausa-$i.res"
    linha "compra pausa-$i: status=${r%% *} tempo=${r##* }s"
    i=$((i + 1))
done
confere "circuito do GET /flight aberto" "$(breaker airlineshub-flight)" "OPEN"
i=$((COMPRAS - 2))
while [ "$i" -le "$COMPRAS" ]; do
    t="$(awk '{print $2}' "$TMP/pausa-$i.res")"
    confere "compra pausa-$i falha rápido (menos de ${RAPIDA} s)" "$(menor_que "$t" "$RAPIDA")" "true"
    i=$((i + 1))
done

linha "despausando o AirlinesHub, sem reiniciar o IMDTravel; esperando ${ABERTO_MS} ms do circuito aberto"
docker compose unpause airlineshub >/dev/null 2>&1
sleep "$(awk -v ms="$ABERTO_MS" 'BEGIN { print ms / 1000 + 1 }')"
r="$(compra volta "${EXEC}-volta" IMD100 2026-12-07 "$EXEC")"
linha "compra depois da volta: status=${r%% *} tempo=${r##* }s degradations=$(jq -c .degradations "$TMP/volta.json" 2>/dev/null)"
confere "a compra volta a sair 201" "${r%% *}" "201"
confere_jq "a compra volta sem degradação" '.degraded == false' "$TMP/volta.json"
confere "circuito do GET /flight fechou sozinho" "$(breaker airlineshub-flight)" "CLOSED"

secao "2. Resposta persistente no GET /convert"
sem_falhas
com_falha exchange "FAULT_CONVERT_P=1 FAULT_CONVERT_TTL_SEC=0"
inicio="$(agora)"
i=1
while [ "$i" -le "$COMPRAS" ]; do
    r="$(compra "resposta-$i" "${EXEC}-resposta-$i" IMD200 2026-12-07 "$EXEC")"
    linha "compra resposta-$i: status=${r%% *} tempo=${r##* }s"
    i=$((i + 1))
done
chamadas="$(logs_json exchange "$inicio" | jq -s --arg p "${EXEC}-resposta-" \
    '[.[] | select(.event == "requisicao.recebida" and ((.path // "") | startswith("/convert")) and ((.cid // "") | startswith($p)))] | length')"
linha "chamadas ao /convert para $COMPRAS compras: $chamadas"
confere "circuito do Exchange aberto" "$(breaker exchange)" "OPEN"
confere "o /convert deixou de receber uma chamada por compra" "$(menor_que "$chamadas" "$COMPRAS")" "true"

secao "Restaurando: dependências sem falha"
sem_falhas
resultado
