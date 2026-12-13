#!/usr/bin/env bash

set -u

unset LC_ALL
export LC_NUMERIC=C

SCRIPT="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
RAIZ="$(cd "$(dirname "$SCRIPT")/.." && pwd)"
BUILD="$RAIZ/evidencias/.build"
SAIDAS="$RAIZ/evidencias/saidas"
IMDTRAVEL="${IMDTRAVEL:-http://localhost:8080}"

COMPRAS="${COMPRAS:-150}"
INTERVALO_MS="${INTERVALO_MS:-250}"
INTERVALO_S="$(awk -v m="$INTERVALO_MS" 'BEGIN { printf "%.3f", m / 1000 }')"
MAX_TIME="${MAX_TIME:-60}"
PRAZO_MS="${PRAZO_MS:-5000}"
ESPERA_BONUS="${ESPERA_BONUS:-120}"

F_FLIGHT_P="${FAULT_FLIGHT_P:-0.05}";   F_FLIGHT_TTL="${FAULT_FLIGHT_TTL_SEC:-2}"
F_SELL_P="${FAULT_SELL_P:-0.05}";       F_SELL_TTL="${FAULT_SELL_TTL_SEC:-2}"
F_CONVERT_P="${FAULT_CONVERT_P:-0.15}"; F_CONVERT_TTL="${FAULT_CONVERT_TTL_SEC:-0}"
F_BONUS_P="${FAULT_BONUS_P:-0.05}";     F_BONUS_TTL="${FAULT_BONUS_TTL_SEC:-3}"

for v in $(env | grep -o '^FAULT_[A-Z_]*'); do unset "$v"; done
unset IMAGE_TAG

PARES=""
for voo in IMD100 IMD200 IMD300; do
    for d in 01 02 03 04 05 06 07; do PARES="$PARES $voo:2026-12-$d"; done
done
PARES="${PARES# }"

titulo() { printf '\n== %s\n' "$*"; }
linha()  { printf '   %s\n' "$*"; }
erro()   { echo "erro: $*" >&2; exit 2; }

slug() { echo "$1" | tr 'A-Z' 'a-z'; }

dc() { docker compose -f "$RAIZ/docker-compose.yml" -f "$BUILD/compose-$(slug "$TAG").yml" "$@"; }

_compra() {
    local i="$1" n par voo dia cid inicio r codigo tempo corpo resumo
    n=$(echo "$PARES" | wc -w)
    par="$(echo "$PARES" | tr ' ' '\n' | sed -n "$(( (i - 1) % n + 1 ))p")"
    voo="${par%%:*}"; dia="${par#*:}"
    cid="${CID_PREFIXO}-$(printf '%04d' "$i")"
    inicio="$(date -u +%H:%M:%S)"
    r="$(curl -s --max-time "$MAX_TIME" -o "$TMPC/corpo$i" -w '%{http_code} %{time_total}' \
        -X POST "$IMDTRAVEL/buyTicket" -H 'Content-Type: application/json' \
        -H "X-Correlation-Id: $cid" \
        -d "{\"flight\":\"$voo\",\"day\":\"$dia\",\"user\":\"$USUARIO\"}")"
    codigo="${r%% *}"; tempo="${r#* }"
    corpo="$(jq -c . "$TMPC/corpo$i" 2>/dev/null)"
    [ -n "$corpo" ] || corpo='{}'
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$i" "$cid" "$voo" "$dia" "$inicio" "$codigo" "$tempo" "$corpo" \
        > "$TMPC/linha$i"

    case "$codigo" in
        201) resumo="$(echo "$corpo" | jq -r '"valueBRL=\(.valueBRL) rate=\(.rate)"
                        + (if (.degradations // []) | length > 0 then "  " + (.degradations | join(",")) else "" end)')" ;;
        200) resumo="$(echo "$corpo" | jq -r '(.degradations // []) | join(",")')" ;;
        000) resumo="sem resposta em ${MAX_TIME}s" ;;
        *)   resumo="$(echo "$corpo" | jq -r '.error // .detail // empty' 2>/dev/null)" ;;
    esac
    printf '   %s  #%-4s %-7s %s  %-4s %7.3fs  %s\n' "$inicio" "$i" "$voo" "$dia" "$codigo" "$tempo" "$resumo"
}

montar() {
    TAG="$1"
    git -C "$RAIZ" rev-parse -q --verify "refs/tags/$TAG" >/dev/null || erro "a tag $TAG não existe"
    local s; s="$(slug "$TAG")"
    rm -rf "${BUILD:?}/$TAG"
    mkdir -p "$BUILD/$TAG"
    git -C "$RAIZ" archive "$TAG" imdtravel | tar -x -C "$BUILD/$TAG" || erro "não consegui extrair imdtravel/ da tag $TAG"
    cat > "$BUILD/compose-$s.yml" <<EOF
services:
  imdtravel:
    image: imdtravel-aval:$s
    build:
      context: $BUILD/$TAG/imdtravel
      dockerfile: Dockerfile
EOF
    if [ "${2:-}" = "construir" ] || ! docker image inspect "imdtravel-aval:$s" >/dev/null 2>&1; then
        titulo "Construindo o IMDTravel da tag $TAG"
        dc build imdtravel || erro "a construção do IMDTravel da tag $TAG falhou"
    fi
}

preparar() {
    montar BASELINE construir
    montar FAULT-TOLERANT construir
    titulo "Baixando as dependências (tag parte2)"
    dc pull airlineshub exchange fidelity || linha "não consegui baixar; uso as imagens locais"
}

maquina() {
    local mem
    if [ -r /proc/meminfo ]; then
        mem="$(awk '/MemTotal/ {printf "%.0f GB", $2 / 1048576}' /proc/meminfo)"
    else
        mem="$(sysctl -n hw.memsize 2>/dev/null | awk '{printf "%.0f GB", $1 / 1073741824}')"
    fi
    echo "$(uname -srm), $(getconf _NPROCESSORS_ONLN 2>/dev/null) núcleos, $mem"
}

caminho() {
    jq -r --arg cid "$1" '
        select(.cid == $cid)
        | [ ((.ts // "") | tostring | .[11:23]), (.svc // "-"), (.event // "-"),
            (if .ms != null then "ms=\(.ms)" else "" end),
            (if .path then .path else "" end),
            (if .status then "status=\(.status)" else "" end),
            (if .statusOmitido then "statusOmitido=\(.statusOmitido)" else "" end),
            (if .variante then "variante=\(.variante) rateEnviado=\(.rateEnviado)" else "" end) ]
        | map(select(. != "")) | join("  ")' "$OUT/logs.jsonl" | sort | sed 's/^/      /'
}

primeira() { awk -F'\t' -v t="$1" 'NR > 1 && index($8, t) { print $2; exit }' "$OUT/compras.tsv"; }
quantas()  { awk -F'\t' -v t="$1" 'NR > 1 && index($8, t) { n++ } END { print n + 0 }' "$OUT/compras.tsv"; }

evidencia() {
    local nome="$1" texto="$2" n cid
    n="$(quantas "$texto")"
    printf '\n-- %s: %s compra(s) com %s\n' "$nome" "$n" "$texto"
    if [ "$n" -gt 0 ]; then
        cid="$(primeira "$texto")"
        echo "   exemplo: $cid"
        caminho "$cid"
    fi
}

rodar_uma() {
    local versao_ft=0 t0 t1 espera q ttl_max
    TAG="$1"; OUT="$2"
    montar "$TAG"

    EXEC="$(date +%s)"
    USUARIO="aval$(slug "$TAG" | tr -d '-')$EXEC"
    CID_PREFIXO="$(slug "$TAG")-$EXEC"
    TMPC="$(mktemp -d)"
    export IMDTRAVEL MAX_TIME PARES USUARIO CID_PREFIXO TMPC

    titulo "Execução contra a tag $TAG ($(git -C "$RAIZ" rev-parse --short "$TAG"))"
    linha "$COMPRAS compras, uma a cada $INTERVALO_MS ms, distribuídas entre os 21 pares (voo, dia)"
    linha "Tempo    FAULT_FLIGHT_P=$F_FLIGHT_P FAULT_FLIGHT_TTL_SEC=$F_FLIGHT_TTL"
    linha "Omissão  FAULT_SELL_P=$F_SELL_P FAULT_SELL_TTL_SEC=$F_SELL_TTL"
    linha "Resposta FAULT_CONVERT_P=$F_CONVERT_P FAULT_CONVERT_TTL_SEC=$F_CONVERT_TTL"
    linha "Crash    FAULT_BONUS_P=$F_BONUS_P FAULT_BONUS_TTL_SEC=$F_BONUS_TTL"

    titulo "Estado limpo: derrubando tudo, com o volume, e subindo com as quatro falhas"
    dc down -v --remove-orphans >/dev/null 2>&1
    if ! env FAULT_FLIGHT_P="$F_FLIGHT_P" FAULT_FLIGHT_TTL_SEC="$F_FLIGHT_TTL" \
             FAULT_SELL_P="$F_SELL_P" FAULT_SELL_TTL_SEC="$F_SELL_TTL" \
             FAULT_CONVERT_P="$F_CONVERT_P" FAULT_CONVERT_TTL_SEC="$F_CONVERT_TTL" \
             FAULT_BONUS_P="$F_BONUS_P" FAULT_BONUS_TTL_SEC="$F_BONUS_TTL" \
             docker compose -f "$RAIZ/docker-compose.yml" -f "$BUILD/compose-$(slug "$TAG").yml" \
             up -d --wait > "$TMPC/up.log" 2>&1; then
        cat "$TMPC/up.log"
        dc logs --no-log-prefix 2>/dev/null | grep -m3 -i "FAULT_\|IllegalArgument" >&2
        erro "os serviços não subiram com essa configuração"
    fi
    linha "pronto"

    {
        echo "tag=$TAG"
        echo "commit=$(git -C "$RAIZ" rev-parse "$TAG")"
        echo "data=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "maquina=$(maquina)"
        echo "compras=$COMPRAS"
        echo "intervalo_ms=$INTERVALO_MS"
        echo "max_time=$MAX_TIME"
        echo "prazo_ms=$PRAZO_MS"
        echo "usuario=$USUARIO"
        echo "# efetivo nos containers:"
        for svc in airlineshub exchange fidelity; do
            dc exec -T "$svc" printenv < /dev/null | grep -E '^(FAULT_|CATALOG_SEATS|EXCHANGE_M)' | sort
        done
        dc exec -T imdtravel printenv < /dev/null \
            | grep -E '^(BUY_|CONNECT_|FLIGHT_|CONVERT_|SELL_|BONUS_|RATE_|BREAKER_|MAX_IN)' | sort
        echo "# imagens:"
        dc config --images 2>/dev/null
    } | tr -d '\r' > "$OUT/parametros.txt"
    TAXA_MIN="$(grep '^EXCHANGE_MIN=' "$OUT/parametros.txt" | cut -d= -f2)"
    TAXA_MAX="$(grep '^EXCHANGE_MAX=' "$OUT/parametros.txt" | cut -d= -f2)"
    SEATS="$(grep '^CATALOG_SEATS=' "$OUT/parametros.txt" | cut -d= -f2)"
    [ "$COMPRAS" -gt $(( 21 * SEATS )) ] && linha "aviso: $COMPRAS compras passam dos $(( 21 * SEATS )) assentos do catálogo"

    POLL=""
    if curl -sf --max-time 3 "$IMDTRAVEL/status" >/dev/null 2>&1; then
        versao_ft=1
        (
            while :; do
                s="$(curl -s --max-time 2 "$IMDTRAVEL/status")"
                if echo "$s" | jq -e . >/dev/null 2>&1; then
                    printf '{"ts":"%s","status":%s}\n' "$(date -u +%H:%M:%S)" "$s" >> "$OUT/status.jsonl"
                fi
                sleep 1
            done
        ) &
        POLL=$!
    fi
    trap '[ -n "$POLL" ] && kill "$POLL" 2>/dev/null; echo; echo "interrompido"; exit 130' INT

    INICIO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    sleep 1

    titulo "Compras (hora UTC, nº, voo, dia, status, tempo, resultado)"
    t0="$(date +%s)"
    PIDS=""
    i=1
    while [ "$i" -le "$COMPRAS" ]; do
        bash "$SCRIPT" _compra "$i" &
        PIDS="$PIDS $!"
        i=$(( i + 1 ))
        [ "$i" -le "$COMPRAS" ] && sleep "$INTERVALO_S"
    done
    for p in $PIDS; do wait "$p"; done
    t1="$(date +%s)"
    linha "$COMPRAS compras em $(( t1 - t0 )) s"

    ttl_max="$(printf '%s\n' "$F_FLIGHT_TTL" "$F_SELL_TTL" "$F_BONUS_TTL" | sort -n | tail -1)"
    sleep $(( ttl_max + 1 ))

    if [ "$versao_ft" -eq 1 ]; then
        titulo "Esperando a fila de bônus esvaziar (até ${ESPERA_BONUS}s)"
        espera=0
        while :; do
            q="$(curl -s --max-time 2 "$IMDTRAVEL/status" | jq -r '.bonusQueueSize // empty' 2>/dev/null)"
            [ "$q" = "0" ] && { linha "fila vazia depois de ${espera}s"; break; }
            [ "$espera" -ge "$ESPERA_BONUS" ] && { linha "a fila ainda tem $q bônus depois de ${espera}s"; break; }
            sleep 2; espera=$(( espera + 2 ))
        done
    fi
    [ -n "$POLL" ] && kill "$POLL" 2>/dev/null
    trap - INT

    titulo "Balanço"
    printf 'n\tcid\tvoo\tdia\tinicio_utc\tstatus\ttempo_s\tcorpo\n' > "$OUT/compras.tsv"
    i=1
    while [ "$i" -le "$COMPRAS" ]; do
        cat "$TMPC/linha$i" >> "$OUT/compras.tsv" 2>/dev/null
        i=$(( i + 1 ))
    done
    rm -rf "$TMPC"

    cont() { awk -F'\t' -v c="$1" 'NR > 1 && $6 == c { n++ } END { print n + 0 }' "$OUT/compras.tsv"; }
    TENTADAS=$(( $(wc -l < "$OUT/compras.tsv") - 1 ))
    C201=$(cont 201); C200=$(cont 200); C409=$(cont 409); C500=$(cont 500)
    C502=$(cont 502); C503=$(cont 503); C504=$(cont 504); C000=$(cont 000)
    OUTRAS=$(( TENTADAS - C201 - C200 - C409 - C500 - C502 - C503 - C504 - C000 ))

    read -r T_MEDIO T_P95 T_MAX <<EOF
$(awk -F'\t' 'NR > 1 && $6 != "000" { print $7 * 1000 }' "$OUT/compras.tsv" | sort -n | awk '
    { a[NR] = $1; s += $1 }
    END {
        if (NR == 0) { print "- - -"; exit }
        i = int(NR * 0.95); if (i < NR * 0.95) i++; if (i < 1) i = 1
        printf "%.0f %.0f %.0f\n", s / NR, a[i], a[NR]
    }')
EOF
    SIMULTANEAS=$(awk -F'\t' -v iv="$INTERVALO_MS" 'NR > 1 {
            ini = ($1 - 1) * iv; print ini, 1; print ini + $7 * 1000, -1 }' "$OUT/compras.tsv" \
        | sort -n -k1,1 -k2,2n | awk '{ c += $2; if (c > m) m = c } END { print m + 0 }')
    ACIMA_PRAZO=$(awk -F'\t' -v p="$PRAZO_MS" 'NR > 1 && $7 * 1000 > p { n++ } END { print n + 0 }' "$OUT/compras.tsv")

    curl -s --max-time 10 "$IMDTRAVEL/sales" > "$OUT/vendas.json"
    VENDAS=$(jq --arg u "$USUARIO" '[.[] | select(.user == $u)] | length' "$OUT/vendas.json")
    INVALIDAS=$(jq --arg u "$USUARIO" --argjson min "$TAXA_MIN" --argjson max "$TAXA_MAX" '
        [.[] | select(.user == $u)
             | select(.valueUSD == 0 or (.valueBRL / .valueUSD) < $min or (.valueBRL / .valueUSD) > $max)]
        | length' "$OUT/vendas.json")
    dc exec -T imdtravel cat /app/data/sales/uncertain-sales.jsonl < /dev/null > "$OUT/vendas-incertas.jsonl" 2>/dev/null
    [ -s "$OUT/vendas-incertas.jsonl" ] || rm -f "$OUT/vendas-incertas.jsonl"
    INCERTAS=$( [ -f "$OUT/vendas-incertas.jsonl" ] && wc -l < "$OUT/vendas-incertas.jsonl" | tr -d ' ' || echo 0)

    linha "lendo o estoque dos 21 pares no AirlinesHub..."
    CONSUMIDOS=0
    for par in $PARES; do
        livres="$(dc exec -T airlineshub curl -s --max-time 120 \
            "http://localhost:8080/flight?flight=${par%%:*}&day=${par#*:}" < /dev/null | jq -r '.seatsAvailable // empty')"
        if [ -z "$livres" ]; then CONSUMIDOS="?"; break; fi
        CONSUMIDOS=$(( CONSUMIDOS + SEATS - livres ))
    done
    if [ "$CONSUMIDOS" = "?" ]; then SEM_VENDA="?"; else SEM_VENDA=$(( CONSUMIDOS - VENDAS )); fi

    CREDITADOS="?"
    espera=0
    while [ "$espera" -lt 60 ]; do
        CREDITADOS="$(dc exec -T imdtravel curl -s --max-time 5 "http://fidelity:8080/points?user=$USUARIO" < /dev/null \
            | jq -r '.entries | length' 2>/dev/null)"
        [ -n "$CREDITADOS" ] && break
        CREDITADOS="?"; sleep 2; espera=$(( espera + 2 ))
    done

    {
        echo "tag=$TAG"
        echo "tentadas=$TENTADAS"
        echo "s201=$C201"; echo "s200=$C200"; echo "s409=$C409"; echo "s500=$C500"
        echo "s502=$C502"; echo "s503=$C503"; echo "s504=$C504"; echo "s000=$C000"; echo "outras=$OUTRAS"
        echo "tempo_medio_ms=$T_MEDIO"; echo "tempo_p95_ms=$T_P95"; echo "tempo_max_ms=$T_MAX"
        echo "acima_prazo=$ACIMA_PRAZO"; echo "simultaneas_max=$SIMULTANEAS"
        echo "vendas=$VENDAS"; echo "vendas_invalidas=$INVALIDAS"; echo "vendas_incertas=$INCERTAS"
        echo "assentos_consumidos=$CONSUMIDOS"; echo "assentos_sem_venda=$SEM_VENDA"
        echo "bonus_devidos=$VENDAS"; echo "bonus_creditados=$CREDITADOS"
        echo "duracao_s=$(( t1 - t0 ))"
    } > "$OUT/resumo.env"

    {
        printf '%-48s %s\n' "compras tentadas" "$TENTADAS"
        printf '%-48s %s\n' "concluídas (201)" "$C201"
        printf '%-48s %s\n' "venda incerta declarada (200 sale-unknown)" "$C200"
        printf '%-48s %s\n' "409 / 500 / 502 / 503 / 504" "$C409 / $C500 / $C502 / $C503 / $C504"
        printf '%-48s %s\n' "sem resposta em ${MAX_TIME}s / outros códigos" "$C000 / $OUTRAS"
        printf '%-48s %s\n' "tempo de resposta médio / p95 / máximo (ms)" "$T_MEDIO / $T_P95 / $T_MAX"
        printf '%-48s %s\n' "acima do prazo total (${PRAZO_MS} ms)" "$ACIMA_PRAZO"
        printf '%-48s %s\n' "máximo de compras simultâneas" "$SIMULTANEAS"
        printf '%-48s %s\n' "vendas registradas em /sales" "$VENDAS"
        printf '%-48s %s\n' "vendas com valor inválido em /sales" "$INVALIDAS  (taxa fora de [$TAXA_MIN, $TAXA_MAX])"
        printf '%-48s %s\n' "vendas incertas declaradas" "$INCERTAS"
        printf '%-48s %s\n' "assentos consumidos no AirlinesHub" "$CONSUMIDOS"
        printf '%-48s %s\n' "assentos consumidos sem venda registrada" "$SEM_VENDA"
        printf '%-48s %s\n' "bônus devidos (vendas registradas) × creditados" "$VENDAS × $CREDITADOS"
        echo
        echo "erros por tipo:"
        awk -F'\t' 'NR > 1' "$OUT/compras.tsv" | cut -f8 | jq -r '.error // empty' 2>/dev/null \
            | sort | uniq -c | sort -rn | sed 's/^/   /'
        echo "degradações declaradas nas respostas:"
        awk -F'\t' 'NR > 1' "$OUT/compras.tsv" | cut -f8 | jq -r '(.degradations // [])[]' 2>/dev/null \
            | sort | uniq -c | sort -rn | sed 's/^/   /'
    } | tee "$OUT/resumo.txt" | sed 's/^/   /'

    dc logs --no-log-prefix --since "$INICIO" 2>/dev/null | jq -cR 'fromjson? // empty' > "$OUT/logs.jsonl"
    jq -r '"\(.svc // "-") \(.event // "-")"' "$OUT/logs.jsonl" | sort | uniq -c | sort -k2 > "$OUT/eventos.txt"

    {
        echo "Evidências dos mecanismos — tag $TAG"
        echo "(caminho de cada exemplo pelos logs: hora, serviço, evento, detalhes)"
        printf '\n-- Prazo total: %s compra(s) acima de %s ms; máximo %s ms\n' "$ACIMA_PRAZO" "$PRAZO_MS" "$T_MAX"
        evidencia "Prazo total" '"error":"deadline-exceeded"'
        evidencia "Venda incerta" '"sale-unknown"'
        evidencia "Validação da taxa (sem cache)" '"error":"invalid-rate"'
        evidencia "Cache da taxa" '"rate-cached"'
        evidencia "Cache do preço" '"flight-cached"'
        evidencia "Circuit breaker" '"error":"dependency-circuit-open"'
        evidencia "Fila de bônus" '"bonus-pending"'
        evidencia "Limite de compras simultâneas" '"error":"too-many-requests"'
        if [ -s "$OUT/status.jsonl" ]; then
            printf '\n-- Circuit breaker no GET /status: cada mudança de estado (hora UTC)\n'
            jq -r '[.ts, (.status.breakers | to_entries | sort_by(.key) | map("\(.key)=\(.value)") | join(" "))] | @tsv' \
                "$OUT/status.jsonl" | awk -F'\t' '$2 != prev { print "   " $1 "  " $2; prev = $2 }'
            printf '\n-- GET /status ao longo da execução\n'
            jq -s '"   menor availableSlots: \(map(.status.availableSlots) | min)\n   maior bonusQueueSize: \(map(.status.bonusQueueSize) | max)"' \
                -r "$OUT/status.jsonl"
        fi
        printf '\n-- Eventos do log (contagem por serviço)\n'
        sed 's/^/   /' "$OUT/eventos.txt"
    } > "$OUT/mecanismos.txt"

    titulo "Evidências dos mecanismos"
    linha "em $OUT/mecanismos.txt"
    titulo "Saídas"
    linha "$OUT"
}

rodar() {
    local tag="$1" out
    out="$SAIDAS/$tag-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$out"
    rodar_uma "$tag" "$out" 2>&1 | tee "$out/saida.txt"
    ULTIMA="$out"
}

valor() { grep "^$2=" "$1/resumo.env" 2>/dev/null | head -1 | cut -d= -f2-; }

tabela() {
    local a="$1" b="$2" chaves
    [ -f "$a/resumo.env" ] && [ -f "$b/resumo.env" ] || erro "faltam os resumo.env em $a ou $b"
    chaves='^(compras|intervalo_ms|max_time|prazo_ms|FAULT_[A-Z_]*|CATALOG_SEATS|EXCHANGE_MIN|EXCHANGE_MAX)='
    if ! diff <(grep -E "$chaves" "$a/parametros.txt") <(grep -E "$chaves" "$b/parametros.txt") >/dev/null; then
        echo "AVISO: as duas execuções não usaram os mesmos parâmetros:"
        diff <(grep -E "$chaves" "$a/parametros.txt") <(grep -E "$chaves" "$b/parametros.txt")
        echo
    fi
    l() { printf '| %s | %s | %s |\n' "$1" "$2" "$3"; }
    v() { valor "$a" "$1"; }
    w() { valor "$b" "$1"; }
    echo "| Medida | $(v tag) | $(w tag) |"
    echo "|---|---|---|"
    l "Compras tentadas" "$(v tentadas)" "$(w tentadas)"
    l "Compras concluídas (201)" "$(v s201)" "$(w s201)"
    l "Venda incerta declarada (200)" "$(v s200)" "$(w s200)"
    l "409" "$(v s409)" "$(w s409)"
    l "500" "$(v s500)" "$(w s500)"
    l "502" "$(v s502)" "$(w s502)"
    l "503" "$(v s503)" "$(w s503)"
    l "504" "$(v s504)" "$(w s504)"
    l "Sem resposta" "$(v s000)" "$(w s000)"
    l "Outros códigos" "$(v outras)" "$(w outras)"
    l "Tempo de resposta médio (ms)" "$(v tempo_medio_ms)" "$(w tempo_medio_ms)"
    l "Tempo de resposta p95 (ms)" "$(v tempo_p95_ms)" "$(w tempo_p95_ms)"
    l "Tempo de resposta máximo (ms)" "$(v tempo_max_ms)" "$(w tempo_max_ms)"
    l "Compras acima do prazo total" "$(v acima_prazo)" "$(w acima_prazo)"
    l "Vendas registradas em /sales" "$(v vendas)" "$(w vendas)"
    l "Vendas com valor inválido em /sales" "$(v vendas_invalidas)" "$(w vendas_invalidas)"
    l "Assentos consumidos sem venda registrada" "$(v assentos_sem_venda)" "$(w assentos_sem_venda)"
    l "… dos quais declarados como venda incerta" "$(v vendas_incertas)" "$(w vendas_incertas)"
    l "Bônus devidos × creditados" "$(v bonus_devidos) × $(v bonus_creditados)" "$(w bonus_devidos) × $(w bonus_creditados)"
    l "Máximo de compras simultâneas" "$(v simultaneas_max)" "$(w simultaneas_max)"
    l "Duração das compras (s)" "$(v duracao_s)" "$(w duracao_s)"
    echo
    echo "Execuções: \`${a#"$RAIZ"/}\` e \`${b#"$RAIZ"/}\`"
}

ambas() {
    local base ft arq
    preparar
    rodar BASELINE;       base="$ULTIMA"
    rodar FAULT-TOLERANT; ft="$ULTIMA"
    arq="$SAIDAS/comparacao-$(date +%Y%m%d-%H%M%S).md"
    titulo "Comparação"
    tabela "$base" "$ft" | tee "$arq"
    linha "tabela salva em $arq"
}

for dep in git docker curl jq awk; do
    command -v "$dep" >/dev/null 2>&1 || erro "falta o comando: $dep"
done

case "${1:-}" in
    _compra)  _compra "$2" ;;
    preparar) preparar ;;
    rodar)    [ -n "${2:-}" ] || erro "uso: $0 rodar <BASELINE|FAULT-TOLERANT>"; rodar "$2" ;;
    ambas)    ambas ;;
    tabela)   [ -n "${3:-}" ] || erro "uso: $0 tabela <dir BASELINE> <dir FAULT-TOLERANT>"; tabela "$2" "$3" ;;
    *)        cat <<'USO'
uso: evidencias/comparar-versoes.sh <comando>
  preparar              constrói o IMDTravel das duas tags
  rodar <TAG>           uma execução contra BASELINE ou FAULT-TOLERANT
  ambas                 as duas execuções e a tabela comparativa
  tabela <dir> <dir>    só a tabela, de duas execuções já feitas
Parâmetros e saídas: evidencias/README.md
USO
              exit 2 ;;
esac
