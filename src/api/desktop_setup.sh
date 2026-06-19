#!/bin/bash
# Setup script for Claude Desktop (Cowork 3P) — configures third-party inference
# to route through Claude Code AWS Gateway.
#
# Flow:
#   1. Query gateway for OIDC provider info
#   2. Write configLibrary JSON with gateway + OIDC settings
#   3. Write _meta.json to activate the config
#   4. Optionally relaunch Claude Desktop
#
# Usage: curl -fsSL https://<gateway>/auth/setup?client=desktop | bash
#        curl -fsSL https://<gateway>/auth/setup?client=desktop&name=Production | bash
#
# Installed alongside the Claude Code setup — same gateway, different client path.

set -euo pipefail

PROXY_HOST="__PROXY_HOST__"
PROXY_URL="__PROXY_URL__"
CONFIG_NAME="${CCAG_DESKTOP_CONFIG_NAME:-__CONFIG_NAME__}"

# Claude Desktop 3P config location (macOS)
CONFIG_DIR="${HOME}/Library/Application Support/Claude-3p/configLibrary"

echo "Setting up Claude Desktop to use gateway at ${PROXY_URL}..."
echo ""

# 1. Fetch OIDC provider info from the gateway
echo "  Discovering OIDC configuration..."
PROVIDERS_JSON=$(curl -fsSLk --connect-timeout 5 "${PROXY_URL}/auth/providers" 2>/dev/null || echo '{"providers":[]}')
PROVIDER_COUNT=$(echo "$PROVIDERS_JSON" | grep -o '"issuer_url"' | wc -l | tr -d ' ')

if [ "$PROVIDER_COUNT" -eq 0 ]; then
    echo "  WARNING: No OIDC providers found on gateway."
    echo "  The gateway may be configured for virtual keys only."
    echo "  Claude Desktop 3P requires OIDC (interactive) authentication."
    echo ""
    echo "  If using virtual keys, configure Claude Desktop manually via:"
    echo "    Developer → Configure third-party inference"
    exit 1
fi

# Extract first provider's issuer and client_id
ISSUER=$(echo "$PROVIDERS_JSON" | grep -o '"issuer_url":"[^"]*"' | head -1 | cut -d'"' -f4)
CLIENT_ID=$(echo "$PROVIDERS_JSON" | grep -o '"client_id":"[^"]*"' | head -1 | cut -d'"' -f4)

if [ -z "$ISSUER" ] || [ -z "$CLIENT_ID" ]; then
    echo "  ERROR: Could not parse OIDC provider info from gateway."
    echo "  Response: ${PROVIDERS_JSON}"
    exit 1
fi

echo "  Found OIDC provider:"
echo "    Issuer:    ${ISSUER}"
echo "    Client ID: ${CLIENT_ID}"
echo ""

# 2. Generate a config ID (UUID)
if command -v uuidgen &>/dev/null; then
    CONFIG_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')
else
    CONFIG_ID=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || python3 -c 'import uuid; print(uuid.uuid4())')
fi

# 3. Create config directory
mkdir -p "${CONFIG_DIR}"

# 4. Check for existing config — update in-place or create new
META_FILE="${CONFIG_DIR}/_meta.json"
if [ -f "$META_FILE" ]; then
    # Check if there's already a config with this name
    EXISTING_ID=$(python3 -c "
import json, sys
with open('${META_FILE}') as f:
    meta = json.load(f)
for entry in meta.get('entries', []):
    if entry.get('name') == '${CONFIG_NAME}':
        print(entry['id'])
        sys.exit(0)
" 2>/dev/null || echo "")

    if [ -n "$EXISTING_ID" ]; then
        echo "  Updating existing '${CONFIG_NAME}' configuration..."
        CONFIG_ID="$EXISTING_ID"
    else
        echo "  Adding new '${CONFIG_NAME}' configuration..."
    fi
fi

# 5. Write the gateway config
CONFIG_FILE="${CONFIG_DIR}/${CONFIG_ID}.json"
cat > "$CONFIG_FILE" <<EOF
{
  "inferenceProvider": "gateway",
  "inferenceCredentialKind": "interactive",
  "inferenceGatewayBaseUrl": "${PROXY_URL}",
  "inferenceGatewayOidc": {
    "clientId": "${CLIENT_ID}",
    "issuer": "${ISSUER}",
    "bearerTokenType": "id_token"
  }
}
EOF
echo "  Wrote config -> ${CONFIG_FILE}"

# 6. Write/update _meta.json
if [ -f "$META_FILE" ]; then
    # Update meta: set appliedId and add/update entry
    python3 -c "
import json
with open('${META_FILE}') as f:
    meta = json.load(f)
meta['appliedId'] = '${CONFIG_ID}'
entries = meta.get('entries', [])
found = False
for entry in entries:
    if entry['id'] == '${CONFIG_ID}':
        entry['name'] = '${CONFIG_NAME}'
        found = True
        break
if not found:
    entries.append({'id': '${CONFIG_ID}', 'name': '${CONFIG_NAME}'})
meta['entries'] = entries
with open('${META_FILE}', 'w') as f:
    json.dump(meta, f, indent=2)
"
else
    cat > "$META_FILE" <<EOF
{
  "appliedId": "${CONFIG_ID}",
  "entries": [
    {
      "id": "${CONFIG_ID}",
      "name": "${CONFIG_NAME}"
    }
  ]
}
EOF
fi
echo "  Updated _meta.json (applied: ${CONFIG_NAME})"

# 7. Offer to relaunch Claude Desktop
echo ""
echo "✓ Claude Desktop configured for gateway: ${PROXY_URL}"
echo ""
echo "  Next steps:"
echo "    1. Quit Claude Desktop if running (Cmd+Q)"
echo "    2. Relaunch Claude Desktop"
echo "    3. Click 'Continue with gateway' on the login screen"
echo "    4. Sign in with your organization credentials"
echo ""

if [ "${CCAG_AUTO_RELAUNCH:-}" = "1" ]; then
    echo "  Auto-relaunching Claude Desktop..."
    osascript -e 'quit app "Claude"' 2>/dev/null || true
    sleep 2
    open -a "Claude"
else
    read -p "  Relaunch Claude Desktop now? [Y/n] " -n 1 -r REPLY
    echo ""
    if [[ ! "$REPLY" =~ ^[Nn]$ ]]; then
        osascript -e 'quit app "Claude"' 2>/dev/null || true
        sleep 2
        open -a "Claude"
        echo "  Claude Desktop relaunched."
    fi
fi
