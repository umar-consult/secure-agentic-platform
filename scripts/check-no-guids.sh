#!/usr/bin/env bash
# Fails if any Terraform/HCL file in the repo contains a GUID.
#
# Why: tenant IDs, subscription IDs, object IDs and client IDs are all GUIDs.
# None of them should be hardcoded in this public repo: they tie the code to
# one tenant (breaking "deploys unchanged into a second tenant") and they leak
# useful reconnaissance. This is a cheap tripwire, like a DLP rule on egress.
#
# Usage: scripts/check-no-guids.sh [root-dir]   (default: repo root)
# Exit code 0 = clean, 1 = GUID found.
set -euo pipefail

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
guid='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

# *.tf, *.tfvars, *.hcl (including *.tftest.hcl) plus their committed .example variants.
# Skip provider caches; .terraform.lock.hcl only holds hashes, not GUIDs,
# but it is generated so we skip it too.
mapfile -t files < <(
  find "$root" \
    \( -name .git -o -name .terraform \) -prune -o \
    -type f \( -name '*.tf' -o -name '*.tfvars' -o -name '*.hcl' \
               -o -name '*.tfvars.example' -o -name '*.hcl.example' \) \
    ! -name '.terraform.lock.hcl' -print
)

if [ "${#files[@]}" -eq 0 ]; then
  echo "check-no-guids: no Terraform files found under $root"
  exit 0
fi

# The nil GUID (all zeros) is allowed: it identifies nothing and is used as a
# placeholder in offline tests.
nil='00000000-0000-0000-0000-000000000000'

if grep -nEH "$guid" "${files[@]}" | sed "s/$nil//g" | grep -E "$guid"; then
  echo
  echo "check-no-guids: FAILED. Replace the GUID(s) above with a variable, a data source"
  echo "(azurerm_client_config, azurerm_subscription, azurerm_role_definition) or an ARM_* env var."
  exit 1
fi

echo "check-no-guids: OK (${#files[@]} files scanned)"
