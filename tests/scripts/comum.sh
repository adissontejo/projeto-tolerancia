# comum.sh — funções usadas pelos testes da Parte 2 (teste-p*.sh). Não roda sozinho:
# é carregado com `. ./comum.sh` depois do `cd` para a pasta dos scripts.

IMDTRAVEL="${IMDTRAVEL:-http://localhost:${IMDTRAVEL_HOST_PORT:-8080}}"

if [ -z "${COMPOSE_FILE:-}" ] && [ ! -f docker-compose.yml ] && [ ! -f compose.yaml ] \
        && [ -f docker-compose.hub.yml ]; then
    export COMPOSE_FILE=docker-compose.hub.yml
fi

for dep in docker curl jq awk; do
    command -v "$dep" >/dev/null 2>&1 || { echo "falta o comando: $dep" >&2; exit 2; }
done

for v in $(env | grep -o '^FAULT_[A-Z_]*'); do unset "$v"; done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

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

menor_que() { awk -v a="$1" -v b="$2" 'BEGIN { print (a < b) ? "true" : "false" }'; }

agora() { date -u +%Y-%m-%dT%H:%M:%SZ; }

compra() {
    local corpo
    corpo="$(jq -nc --arg f "$3" --arg d "$4" --arg u "$5" '{flight:$f, day:$d, user:$u}')"
    curl -s -o "$TMP/$1.json" -w '%{http_code} %{time_total}' --max-time 60 \
        -H 'Content-Type: application/json' -H "X-Correlation-Id: $2" \
        -d "$corpo" "$IMDTRAVEL/buyTicket"
}

status_imd() { curl -s --max-time 5 "$IMDTRAVEL/status"; }

assentos() {
    docker compose exec -T airlineshub curl -s --max-time 10 \
        "http://localhost:8080/flight?flight=$1&day=$2" < /dev/null | jq -r '.seatsAvailable'
}

logs_json() {
    docker compose logs --no-log-prefix --since "$2" "$1" 2>/dev/null | jq -cR 'fromjson? // empty'
}

reiniciar_imdtravel() {
    docker compose restart imdtravel >/dev/null 2>&1
    docker compose up -d --no-deps --wait imdtravel >/dev/null 2>&1
}

sem_falhas() {
    docker compose unpause airlineshub exchange fidelity >/dev/null 2>&1
    docker compose up -d --force-recreate --wait airlineshub exchange fidelity >/dev/null 2>&1
    reiniciar_imdtravel
}

com_falha() {
    env $2 docker compose up -d --no-deps --force-recreate --wait "$1" >/dev/null 2>&1
    reiniciar_imdtravel
}

trap 'echo; echo "interrompido: restaurando as dependências sem falha"; sem_falhas; rm -rf "$TMP"; exit 130' INT

resultado() {
    trap - INT
    secao "Resultado"
    printf '   %s passaram, %s falharam\n' "$PASSOU" "$FALHOU"
    [ "$FALHOU" -eq 0 ]
}
