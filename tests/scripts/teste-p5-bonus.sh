#!/usr/bin/env bash
#
# teste-p5-bonus.sh — P5: o Fidelity não é essencial. Falha do Fidelity nunca faz a
# compra falhar, e todo bônus devido é creditado, exatamente uma vez, depois que ele volta.
#
# Uso:
#   ./teste-p5-bonus.sh [compras]      (padrão 3)

set -u

IMDTRAVEL="${IMDTRAVEL:-http://localhost:${IMDTRAVEL_HOST_PORT:-8080}}"
COMPRAS="${1:-3}"
VOO="IMD100"
DIA="2026-12-04"
ESPERA_MAX=60

cd "$(dirname "$0")"

if [ -z "${COMPOSE_FILE:-}" ] && [ ! -f docker-compose.yml ] && [ ! -f compose.yaml ] \
        && [ -f docker-compose.hub.yml ]; then
    export COMPOSE_FILE=docker-compose.hub.yml
fi

for dep in docker curl jq; do
    command -v "$dep" >/dev/null 2>&1 || { echo "falta o comando: $dep" >&2; exit 2; }
done

for v in $(env | grep -o '^FAULT_[A-Z_]*'); do unset "$v"; done

TMP="$(mktemp -d)"
EXEC="p5$(date +%s)"

PASSOU=0
FALHOU=0
verde()    { printf '\033[32m%s\033[0m' "$1"; }
vermelho() { printf '\033[31m%s\033[0m' "$1"; }
secao()    { printf '\n\033[1m== %s\033[0m\n' "$1"; }
linha()    { printf '   %s\n' "$*"; }

confere() {
    if [ "$2" = "$3" ]; then
        PASSOU=$((PASSOU + 1)); printf '  %s %s\n' "$(verde ok)" "$1"
    else
        FALHOU=$((FALHOU + 1)); printf '  %s %s — obtido: %s, esperado: %s\n' "$(vermelho FALHOU)" "$1" "$2" "$3"
    fi
}

confere_jq() {
    local r
    r="$(jq -r "$2" "$3" 2>/dev/null)"
    confere "$1" "$r" "true"
    [ "$r" = "true" ] || printf '         recebido: %s\n' "$(head -c 400 "$3" 2>/dev/null || echo '(vazio)')"
}

menos_de_5s() { awk -v t="$1" 'BEGIN { print (t < 5) ? "true" : "false" }'; }

compra() {
    local corpo
    corpo="$(jq -nc --arg f "$VOO" --arg d "$DIA" --arg u "$EXEC" '{flight:$f, day:$d, user:$u}')"
    curl -s -o "$TMP/compra$1.json" -w '%{http_code} %{time_total}' --max-time 60 \
        -H 'Content-Type: application/json' -H "X-Correlation-Id: ${EXEC}-$1" \
        -d "$corpo" "$IMDTRAVEL/buyTicket"
}

fila() { curl -s --max-time 5 "$IMDTRAVEL/status" | jq -r '.bonusQueueSize'; }

pontos() {
    docker compose exec -T imdtravel curl -s --max-time 5 "http://fidelity:8080/points?user=$EXEC" < /dev/null
}

reiniciar_imdtravel() {
    docker compose restart imdtravel >/dev/null 2>&1
    docker compose up -d --no-deps --wait imdtravel >/dev/null 2>&1
}

sem_falhas() {
    docker compose up -d --force-recreate --wait airlineshub exchange fidelity >/dev/null 2>&1
    reiniciar_imdtravel
}

limpar() { sem_falhas; rm -rf "$TMP"; }
trap 'echo; echo "interrompido"; limpar; exit 130' INT

secao "Teste da P5 (Fidelity não essencial) — usuário $EXEC, $COMPRAS compras de $VOO em $DIA"

linha "preparando: dependências sem falha e IMDTravel reiniciado"
sem_falhas
confere "fila de bônus começa vazia" "$(fila)" "0"

secao "Fidelity em Crash: FAULT_BONUS_P=1 FAULT_BONUS_TTL_SEC=10"
FAULT_BONUS_P=1 FAULT_BONUS_TTL_SEC=10 \
    docker compose up -d --no-deps --force-recreate --wait fidelity >/dev/null 2>&1
reiniciar_imdtravel

i=1
while [ "$i" -le "$COMPRAS" ]; do
    r="$(compra "$i")"
    st="${r%% *}"; t="${r##* }"
    linha "compra $i: status=$st tempo=${t}s"
    confere "compra $i responde 201 com o Fidelity fora do ar" "$st" "201"
    confere "compra $i responde em menos de 5 s" "$(menos_de_5s "$t")" "true"
    confere_jq "compra $i declara degraded e bonus-pending" \
        '.degraded == true and ((.degradations // []) | index("bonus-pending") != null)' "$TMP/compra$i.json"
    i=$((i + 1))
done

sleep 2
confere "os $COMPRAS bônus estão na fila enquanto o Fidelity está fora" "$(fila)" "$COMPRAS"

secao "A fila sobrevive a um reinício do IMDTravel"
reiniciar_imdtravel
confere "fila continua com $COMPRAS bônus depois do reinício" "$(fila)" "$COMPRAS"

secao "Fidelity de volta (falha desligada)"
docker compose up -d --no-deps --force-recreate --wait fidelity >/dev/null 2>&1
reiniciar_imdtravel

espera=0
while [ "$(fila)" != "0" ] && [ "$espera" -lt "$ESPERA_MAX" ]; do
    sleep 1; espera=$((espera + 1))
done
linha "fila esvaziou em ~${espera} s depois do IMDTravel voltar"
confere "fila de bônus esvazia sozinha" "$(fila)" "0"

pontos > "$TMP/pontos1.json"
confere "bônus creditados no Fidelity" "$(jq '.entries | length' "$TMP/pontos1.json")" "$COMPRAS"

i=1
while [ "$i" -le "$COMPRAS" ]; do
    n="$(jq --arg c "${EXEC}-$i" '[.entries[] | select(.cid == $c)] | length' "$TMP/pontos1.json")"
    confere "compra $i recebeu exatamente um bônus" "$n" "1"
    i=$((i + 1))
done

linha "esperando 5 s para ver se algum bônus chega repetido..."
sleep 5
pontos > "$TMP/pontos2.json"
confere "nenhum bônus repetido depois" "$(jq '.entries | length' "$TMP/pontos2.json")" "$COMPRAS"

echo
trap - INT
linha "restaurando: dependências sem falha"
limpar

secao "Resultado"
printf '   %s passaram, %s falharam\n' "$PASSOU" "$FALHOU"
[ "$FALHOU" -eq 0 ]
