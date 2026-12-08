#!/usr/bin/env bash
# Proves, with nothing but curl, that this job can become its Azure identity
# and reach (1) the subscription and (2) the state container. Runs before
# Terraform so a trust or RBAC problem fails fast with a clear message, and so
# the pipeline is testable before any Terraform root exists.
#
# The same three hops every OIDC sign-in makes, spelled out:
#   1. Ask GitHub's token service for a JWT for this job. GitHub signs claims
#      it alone knows: repo, event, environment ("sub").
#   2. Give that JWT to Entra ID as a client assertion. Entra checks issuer,
#      audience and sub against the identity's federated credentials and, on
#      a match, returns an Azure access token (about 1 hour).
#   3. Use the Azure token. RBAC decides what it can do.
# Network analogy: 1 is the supplicant's certificate, 2 is RADIUS matching it
# to a policy, 3 is the VLAN/ACL that policy puts you in.
#
# Needs: ARM_TENANT_ID, ARM_CLIENT_ID, ARM_SUBSCRIPTION_ID, STATE_STORAGE_ACCOUNT,
# STATE_CONTAINER (from load-env.sh) and `permissions: id-token: write`.
# FAST-CHANGING: Entra token endpoint behaviour and error codes; verify
# against Microsoft's workload identity federation docs.
set -euo pipefail

: "${ACTIONS_ID_TOKEN_REQUEST_URL:?No OIDC token available: the job needs permissions: id-token: write (and is never given one for fork pull requests).}"

github_jwt() {
  local jwt
  jwt="$(curl -fsS -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=api://AzureADTokenExchange" | jq -r .value)"
  echo "::add-mask::$jwt" >&2
  printf '%s' "$jwt"
}

claims() { # decode a JWT payload (base64url) without verifying it
  local p="${1#*.}"
  p="${p%%.*}"
  p="$(tr '_-' '/+' <<<"$p")"
  while [ $((${#p} % 4)) -ne 0 ]; do p="${p}="; done
  base64 -d <<<"$p"
}

azure_token() { # $1 = resource scope
  local resp code
  resp="$(curl -sS -w '\n%{http_code}' \
    -d "client_id=${ARM_CLIENT_ID}" \
    --data-urlencode "scope=$1" \
    -d "grant_type=client_credentials" \
    --data-urlencode "client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer" \
    --data-urlencode "client_assertion=$(github_jwt)" \
    "https://login.microsoftonline.com/${ARM_TENANT_ID}/oauth2/v2.0/token")"
  code="${resp##*$'\n'}"
  resp="${resp%$'\n'*}"
  if [ "$code" != "200" ]; then
    echo "::error::Entra ID refused the token exchange (HTTP $code): $(jq -r '.error_description // .error' <<<"$resp" | head -1)" >&2
    echo "If the error is AADSTS700213 or AADSTS70021, the federated credential's subject does not match the 'sub' printed above. See docs/pipelines.md, Troubleshooting." >&2
    return 1
  fi
  local tok
  tok="$(jq -r .access_token <<<"$resp")"
  echo "::add-mask::$tok" >&2
  printf '%s' "$tok"
}

# Show what GitHub asserts about this job. The subject is not secret (it is
# the public repo path plus the event or environment) and it is exactly the
# string the federated credential must match.
first="$(github_jwt)"
echo "GitHub OIDC token claims for this job:"
claims "$first" | jq '{sub, repository, repository_id, repository_owner_id, event_name, environment, ref}'

echo "Exchanging for an Azure Resource Manager token..."
arm="$(azure_token "https://management.azure.com/.default")"
code="$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $arm" \
  "https://management.azure.com/subscriptions/${ARM_SUBSCRIPTION_ID}?api-version=2022-12-01")"
if [ "$code" != "200" ]; then
  echo "::error::Signed in, but reading the subscription returned HTTP $code. Check the identity's role assignment at subscription scope."
  exit 1
fi
echo "OK: control plane. The identity can read the subscription."

echo "Exchanging for an Azure Storage token..."
st="$(azure_token "https://storage.azure.com/.default")"
code="$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $st" -H "x-ms-version: 2023-11-03" \
  "https://${STATE_STORAGE_ACCOUNT}.blob.core.windows.net/${STATE_CONTAINER}?restype=container&comp=list&maxresults=1")"
if [ "$code" != "200" ]; then
  echo "::error::Signed in, but listing the state container returned HTTP $code. Check the Storage Blob Data Contributor assignment on the container."
  exit 1
fi
echo "OK: data plane. The identity can read the Terraform state container."
