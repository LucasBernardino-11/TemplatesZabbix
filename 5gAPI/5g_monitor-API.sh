#!/bin/bash
#
# 5g_monitor-API.sh — External check do Zabbix para coletar métricas de células 5G
# a partir do endpoint main-getData.php do painel web do equipamento.
#
# Uso pelo Zabbix (External check):
#   5g_monitor-API.sh[ID,INSTANCE,HOST,DATA,KEY]      -> chega como 5 argumentos
# Uso manual (CLI):
#   ./5g_monitor-API.sh ID INSTANCE HOST DATA KEY
#   ./5g_monitor-API.sh 'ID,INSTANCE,HOST,DATA,KEY'
#
# Sempre devolve um número. Em caso de falha devolve 0 e registra o motivo no log.
#
# Licença: MIT

set -eo pipefail

# ---- Configuração (opcional) ----
# O Zabbix não repassa variáveis de ambiente para external checks, então as opções
# ficam em um arquivo. Tudo tem valor padrão: o arquivo só é necessário para mudar algo.
CONF="${MONITOR_5G_CONF:-/etc/zabbix/5g_monitor_api.conf}"
LOG="/tmp/5g_monitor_api.log"
LAST="/tmp/5g_monitor_api_last_response.txt"
INTERFACE=""          # ex.: ens18 — força a saída por uma interface específica (vazio = rota padrão)
INSECURE="1"          # 1 = aceita certificado autoassinado (-k); 0 = valida o certificado HTTPS
CONNECT_TIMEOUT="5"
MAX_TIME="10"
RETRIES="2"
# shellcheck source=/dev/null
[[ -r "$CONF" ]] && . "$CONF"

log() {
  # Só registra falhas
  echo "[$(date '+%F %T')] $*" >> "$LOG"
}

# Esconde a chave de autenticação nos logs
mascarar() {
  local texto="$1"
  [[ -n "${KEY:-}" ]] && texto="${texto//$KEY/****}"
  printf '%s' "$texto"
}

# ---- Parâmetros ----
# 1) Zabbix (External check): script[ID,INSTANCE,HOST,DATA,KEY] -> 5 argumentos separados
# 2) CLI manual: 'ID,INSTANCE,HOST,DATA,KEY'                    -> 1 argumento CSV
if [[ $# -ge 5 ]]; then
  ID="$1"
  INSTANCE="$2"
  HOST="$3"
  DATA="$4"
  KEY="$5"
else
  ARG="${1:-}"
  IFS=',' read -r ID INSTANCE HOST DATA KEY <<< "$ARG"
fi

if [[ -z "${ID:-}" || -z "${INSTANCE:-}" || -z "${HOST:-}" || -z "${DATA:-}" || -z "${KEY:-}" ]]; then
  log "PARAMETROS_INVALIDOS: $# argumento(s) recebido(s) (esperado: ID INSTANCE HOST DATA KEY ou 'ID,INSTANCE,HOST,DATA,KEY')"
  echo 0
  exit 0
fi

URL="https://${HOST}/${INSTANCE}/main-getData.php"

CURL_OPTS=(
  -4 -s
  --connect-timeout "$CONNECT_TIMEOUT"
  --max-time "$MAX_TIME"
  --retry "$RETRIES"
  --retry-delay 0
  --retry-max-time "$MAX_TIME"
)
[[ "$INSECURE" == "1" ]] && CURL_OPTS+=(-k)
[[ -n "$INTERFACE" ]] && CURL_OPTS+=(--interface "$INTERFACE")

PAYLOAD="ip_auth_key=${KEY}&m=hist&t=1&intr=0.1&group=1&intr_offs=0&json={\"${DATA}\":[${ID}]}"

raw="$(curl "${CURL_OPTS[@]}" "$URL" --data-raw "$PAYLOAD" 2>/dev/null || true)"

# curl não trouxe nada (timeout, DNS, rota, TLS...)
if [[ -z "$raw" ]]; then
  log "CURL_VAZIO: url='$URL' id='$ID' data='$DATA' payload='$(mascarar "$PAYLOAD")'"
  echo 0
  exit 0
fi

# A resposta traz um bloco JavaScript no formato: $c_={...};
line="$(printf "%s" "$raw" | grep -Eo '\$[cC]_=\{.*\};' | head -n 1 || true)"

# Fallback: o bloco pode vir quebrado em várias linhas
if [[ -z "$line" ]]; then
  line="$(printf "%s" "$raw" | tr '\n' ' ' | grep -Eo '\$[cC]_=\{.*\};' | head -n 1 || true)"
fi

if [[ -z "$line" ]]; then
  log "NAO_ACHEI_BLOCO_\$C_: url='$URL' id='$ID' data='$DATA' instance='$INSTANCE' host='$HOST'"
  log "DICA: ver '$LAST' para a ultima resposta completa."
  mascarar "$raw" > "$LAST"
  echo 0
  exit 0
fi

# Extrai o JSON do bloco e devolve o valor mais recente da métrica para a célula
python3 - "$ID" "$DATA" "$line" <<'PY'
import sys, re, json

cell_id = sys.argv[1]
metric  = sys.argv[2]
line    = sys.argv[3]

m = re.search(r'=\s*(\{.*\})\s*;', line, re.S)
if not m:
    print(0)
    sys.exit(0)

try:
    data = json.loads(m.group(1))
    arr = data.get(metric, {}).get(cell_id)
    if not isinstance(arr, list) or not arr:
        print(0)
        sys.exit(0)

    # Se o último elemento for um flag 0/1, o valor é o penúltimo
    if len(arr) >= 2 and arr[-1] in (0, 1):
        print(arr[-2])
    else:
        print(arr[-1])
except Exception:
    print(0)
PY
