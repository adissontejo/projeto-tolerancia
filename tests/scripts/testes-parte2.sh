#!/usr/bin/env bash
#
# testes-parte2.sh — roda os testes de todas as propriedades da Parte 2 (P1 a P7), um de
# cada vez, e mostra um resumo no fim. Leva alguns minutos.
#
# Uso:
#   ./testes-parte2.sh            todos
#   ./testes-parte2.sh p1 p5      só os indicados

set -u
cd "$(dirname "$0")"

TODOS="p1-prazo p2-taxa p3-assento p4-honesta p5-bonus p6-cache p7-breaker"
ESCOLHIDOS=""
if [ "$#" -eq 0 ]; then
    ESCOLHIDOS="$TODOS"
else
    for a in "$@"; do
        for t in $TODOS; do
            case "$t" in "$a"-*|"$a") ESCOLHIDOS="$ESCOLHIDOS $t" ;; esac
        done
    done
fi

RESUMO=""
FALHAS=0
for t in $ESCOLHIDOS; do
    printf '\n\033[1m######## teste-%s.sh\033[0m\n' "$t"
    if bash "./teste-$t.sh"; then
        RESUMO="$RESUMO\n   ok      teste-$t.sh"
    else
        RESUMO="$RESUMO\n   FALHOU  teste-$t.sh"
        FALHAS=$((FALHAS + 1))
    fi
done

printf '\n\033[1m######## Resumo\033[0m'
printf "$RESUMO\n"
[ "$FALHAS" -eq 0 ]
