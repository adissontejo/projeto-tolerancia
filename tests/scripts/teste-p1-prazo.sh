#!/usr/bin/env bash
#
# teste-p1-prazo.sh — P1: nenhuma compra responde depois de 5000 ms, contados da chegada
# da requisição, com qualquer falha da seção 3 e também com uma dependência pausada.
#
# Uso:
#   ./teste-p1-prazo.sh

set -u
cd "$(dirname "$0")"
. ./comum.sh

EXEC="p1$(date +%s)"
LIMITE=5

uma() {
    local r st t
    r="$(compra "$1" "${EXEC}-$1" "$2" "$3" "$EXEC")"
    st="${r%% *}"; t="${r##* }"
    linha "$1: status=$st tempo=${t}s"
    confere "$1 responde em menos de ${LIMITE} s" "$(menor_que "$t" "$LIMITE")" "true"
}

varias() {
    local i r st t lentas=0 maior=0
    i=1
    while [ "$i" -le "$2" ]; do
        ( compra "$1-$i" "${EXEC}-$1-$i" "$3" "$4" "$EXEC" > "$TMP/$1-$i.res" ) &
        i=$((i + 1))
    done
    wait
    i=1
    : > "$TMP/$1.status"
    while [ "$i" -le "$2" ]; do
        r="$(cat "$TMP/$1-$i.res")"; st="${r%% *}"; t="${r##* }"
        echo "$st" >> "$TMP/$1.status"
        [ "$(menor_que "$t" "$LIMITE")" = "true" ] || lentas=$((lentas + 1))
        maior="$(awk -v a="$t" -v b="$maior" 'BEGIN { print (a > b) ? a : b }')"
        i=$((i + 1))
    done
    linha "status: $(sort "$TMP/$1.status" | uniq -c | awk '{printf "%s×%s ", $1, $2}')  maior tempo: ${maior}s"
    confere "as $2 compras simultâneas respondem em menos de ${LIMITE} s" "$lentas" "0"
}

secao "Teste da P1 (prazo total de ${LIMITE} s) — usuário $EXEC"

secao "1. Tempo no GET /flight (janela de 10 s, cache vazio)"
sem_falhas
com_falha airlineshub "FAULT_FLIGHT_P=1 FAULT_FLIGHT_TTL_SEC=10"
uma "tempo" IMD100 2026-12-01

secao "2. Omissão no POST /sell (janela de 10 s)"
sem_falhas
com_falha airlineshub "FAULT_SELL_P=1 FAULT_SELL_TTL_SEC=10"
uma "omissao" IMD100 2026-12-02

secao "3. Dependência pausada"
sem_falhas
for svc in airlineshub exchange fidelity; do
    docker compose pause "$svc" >/dev/null 2>&1
    uma "pausa-$svc" IMD200 2026-12-03
    docker compose unpause "$svc" >/dev/null 2>&1
    reiniciar_imdtravel
done

secao "4. 10 compras simultâneas, sem falha"
sem_falhas
varias "simultaneas" 10 IMD300 2026-12-04

secao "5. 10 compras simultâneas, com Tempo no GET /flight"
com_falha airlineshub "FAULT_FLIGHT_P=1 FAULT_FLIGHT_TTL_SEC=10"
varias "simultaneas-tempo" 10 IMD300 2026-12-05

secao "Restaurando: dependências sem falha"
sem_falhas
resultado
