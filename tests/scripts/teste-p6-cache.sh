#!/usr/bin/env bash
#
# teste-p6-cache.sh — P6: a compra continua possível com o /convert errado ou o /flight
# lento, usando o último dado válido guardado em cache.
#
# Uso:
#   ./teste-p6-cache.sh

set -u

IMDTRAVEL="${IMDTRAVEL:-http://localhost:${IMDTRAVEL_HOST_PORT:-8080}}"
VOO="IMD300"
DIA="2026-12-06"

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
trap 'rm -rf "$TMP"' EXIT
EXEC="p6$(date +%s)"

PASSOU=0
FALHOU=0
verde()    { printf '\033[32m%s\033[0m' "$1"; }
vermelho() { printf '\033[31m%s\033[0m' "$1"; }
amarelo()  { printf '\033[33m%s\033[0m' "$1"; }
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

compra() {
    local corpo
    corpo="$(jq -nc --arg f "$VOO" --arg d "$DIA" --arg u "$EXEC" '{flight:$f, day:$d, user:$u}')"
    curl -s -o "$TMP/$1.json" -w '%{http_code} %{time_total}' --max-time 60 \
        -H 'Content-Type: application/json' -H "X-Correlation-Id: $2" \
        -d "$corpo" "$IMDTRAVEL/buyTicket"
}

ip_de() {
    docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1" 2>/dev/null
}

reiniciar_imdtravel() {
    docker compose restart imdtravel >/dev/null 2>&1
    docker compose up -d --no-deps --wait imdtravel >/dev/null 2>&1
}

sem_falhas() {
    docker compose up -d --force-recreate --wait airlineshub exchange fidelity >/dev/null 2>&1
    reiniciar_imdtravel
}

menos_de_5s() { awk -v t="$1" 'BEGIN { print (t < 5) ? "true" : "false" }'; }

falha_atingiu() {
    docker compose logs --no-log-prefix --since "$3" "$1" 2>/dev/null \
        | jq -cR 'fromjson? // empty' \
        | jq -s --arg cid "$2" 'any(.[]; .cid == $cid and .event == "falha.aplicada" and .disparou == true)'
}

caso() {
    local nome="$1" svc="$2" falha="$3" degr="$4" campo="$5"
    local r1 r2 st1 st2 t2 v1 v2 ip_antes ip_depois inicio atingiu

    secao "P6 · $nome: $falha em $svc"

    linha "preparando: dependências sem falha e IMDTravel reiniciado (cache vazio)"
    sem_falhas

    r1="$(compra "${nome}-1" "${EXEC}-${nome}-1")"
    st1="${r1%% *}"
    confere "compra sem falha responde 201" "$st1" "201"
    confere_jq "compra sem falha não é degradada" '.degraded == false' "$TMP/${nome}-1.json"
    v1="$(jq -r ".$campo" "$TMP/${nome}-1.json")"
    linha "$campo da compra sem falha: $v1"

    ip_antes="$(ip_de "$svc")"
    linha "ligando a falha: recriando $svc com $falha (o IMDTravel NÃO é reiniciado)"
    env $falha docker compose up -d --no-deps --force-recreate --wait "$svc" >/dev/null 2>&1
    ip_depois="$(ip_de "$svc")"
    if [ "$ip_antes" != "$ip_depois" ]; then
        linha "$(amarelo aviso): o IP de $svc mudou ($ip_antes → $ip_depois); a JVM pode ainda usar o antigo"
    fi

    inicio="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    r2="$(compra "${nome}-2" "${EXEC}-${nome}-2")"
    st2="${r2%% *}"; t2="${r2##* }"
    linha "compra com falha: status=$st2 tempo=${t2}s"
    confere "compra com falha responde 201" "$st2" "201"
    confere_jq "compra com falha declara degraded=true" '.degraded == true' "$TMP/${nome}-2.json"
    confere_jq "degradations contém $degr" "(.degradations // []) | index(\"$degr\") != null" "$TMP/${nome}-2.json"
    v2="$(jq -r ".$campo" "$TMP/${nome}-2.json")"
    confere "$campo usado é o do cache (o da compra anterior)" "$v2" "$v1"
    confere_jq "rate usado está em [5.0, 6.0]" '(.rate|type) == "number" and .rate >= 5 and .rate <= 6' "$TMP/${nome}-2.json"
    confere "resposta em menos de 5 s" "$(menos_de_5s "$t2")" "true"

    sleep 1
    atingiu="$(falha_atingiu "$svc" "${EXEC}-${nome}-2" "$inicio")"
    confere "a falha de $svc atingiu a compra (falha.aplicada no log)" "$atingiu" "true"

    linha "desligando a falha"
    sem_falhas
}

secao "Teste da P6 (cache de taxa e de preço) — usuário $EXEC, $VOO em $DIA"

caso "taxa"  "exchange"    "FAULT_CONVERT_P=1 FAULT_CONVERT_TTL_SEC=0" "rate-cached"   "rate"
caso "preco" "airlineshub" "FAULT_FLIGHT_P=1 FAULT_FLIGHT_TTL_SEC=5"   "flight-cached" "valueUSD"

secao "Resultado"
printf '   %s passaram, %s falharam\n' "$PASSOU" "$FALHOU"
[ "$FALHOU" -eq 0 ]
