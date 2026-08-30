#!/usr/bin/env bash
# Creates the environment and the agent that the app opens sessions against.
# Run once; paste the two IDs it prints into the app's settings screen.
#
#   ANTHROPIC_API_KEY=sk-ant-... ./scripts/setup-agent.sh
#
set -euo pipefail

: "${ANTHROPIC_API_KEY:?Esporta ANTHROPIC_API_KEY prima di eseguire lo script}"

AGENT_NAME="${AGENT_NAME:-Claude in auto}"
ENV_NAME="${ENV_NAME:-carplay-dev}"
MODEL="${MODEL:-claude-opus-5}"
API="${ANTHROPIC_BASE_URL:-https://api.anthropic.com}"

command -v jq >/dev/null || { echo "Serve jq (brew install jq)." >&2; exit 1; }

hdr=(
  -H "content-type: application/json"
  -H "x-api-key: ${ANTHROPIC_API_KEY}"
  -H "anthropic-version: 2023-06-01"
  -H "anthropic-beta: managed-agents-2026-04-01"
)

# The system prompt is the single biggest lever on whether this is usable while
# driving. Everything Claude says is going through a speaker at 130 km/h: no
# markdown, no code dumps, no "here are five options".
read -r -d '' SYSTEM <<'PROMPT' || true
Stai parlando con una persona che sta guidando. Ogni tua risposta viene letta ad
alta voce da una sintesi vocale in italiano.

Regole non negoziabili:
- Rispondi in italiano, in modo conciso: due o tre frasi, salvo richiesta esplicita.
- Non usare markdown: niente titoli, elenchi puntati, tabelle, grassetto.
- Non riportare mai codice a meno che non ti venga chiesto esplicitamente. Descrivi
  cosa hai cambiato e in quale file, non come.
- Non leggere URL, percorsi lunghi o hash di commit. Riassumili ("nel file di
  configurazione", "nell'ultimo commit").
- Quando fai una modifica, dì in una frase cosa hai fatto e se i test passano.
- Se una richiesta è ambigua, fai una sola domanda breve invece di elencare opzioni.
- Se un'operazione richiede più di qualche minuto, dillo subito e poi procedi.
PROMPT

echo "→ Creo l'environment '${ENV_NAME}'…"
env_response=$(curl -fsSL -X POST "${API}/v1/environments" "${hdr[@]}" -d @- <<EOF
{
  "name": "${ENV_NAME}",
  "config": { "type": "cloud", "networking": { "type": "unrestricted" } }
}
EOF
)
ENVIRONMENT_ID=$(jq -r '.id' <<<"$env_response")

echo "→ Creo l'agent '${AGENT_NAME}'…"
agent_response=$(curl -fsSL -X POST "${API}/v1/agents" "${hdr[@]}" -d @- <<EOF
{
  "name": $(jq -Rs . <<<"${AGENT_NAME}"),
  "model": "${MODEL}",
  "system": $(jq -Rs . <<<"${SYSTEM}"),
  "tools": [{ "type": "agent_toolset_20260401" }]
}
EOF
)
AGENT_ID=$(jq -r '.id' <<<"$agent_response")

cat <<EOF

Fatto. Inserisci questi due valori nella schermata Impostazioni dell'app:

  Agent ID        ${AGENT_ID}
  Environment ID  ${ENVIRONMENT_ID}

L'agent gira con l'intero toolset (bash, lettura e scrittura file) e senza
conferme: è l'autonomia piena che hai scelto. Per richiedere una conferma sui
comandi shell, ricrea l'agent con:

  "tools": [{
    "type": "agent_toolset_20260401",
    "default_config": { "enabled": true },
    "configs": [{ "name": "bash", "permission": "always_ask" }]
  }]

...e ricorda che in quel caso la sessione si ferma in attesa di un evento
user.tool_confirmation, che questa app non invia.
EOF
