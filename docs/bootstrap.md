# Bootstrap: Terraform state and deployment identities

`bootstrap/` is the one Terraform root you run by hand, once per environment
(one environment = one Entra tenant + one subscription). It creates the things
every other root depends on:

| Resource | Name | Security purpose |
|---|---|---|
| Resource group | `rg-tfstate-<env_key>` | Blast-radius boundary for state and pipeline identities, separate from workloads |
| Storage account | `sttf<envkey><4 random>` | Holds state. Shared keys off (Entra ID only), TLS 1.2, no public blobs, no local users, same-tenant copy only, double encryption, versioning, 7-day soft delete |
| Container | `tfstate` | Private. Data-plane roles are scoped here, not to the whole account |
| Delete lock | `lock-tfstate-<env_key>` | `CanNotDelete` on the resource group. Contributor cannot remove it |
| Managed identity | `id-tf-plan-<env_key>` | Used by pull request plans. Reader on the subscription |
| Managed identity | `id-tf-apply-<env_key>` | Used by environment-gated applies. Contributor on the subscription, plus Role Based Access Control Administrator limited by a condition (see [Delegated role assignment](#delegated-role-assignment)) |
| Federated credentials | one per identity | GitHub OIDC trust. No client secrets exist anywhere |
| Role assignments | see `bootstrap/identity.tf` | Least privilege, control plane and data plane assigned separately |
| `envs/<env_key>/backend.hcl` | local file | Backend settings for the other roots (gitignored, see `envs/README.md`) |

Its own state is **local** (it cannot store state in a backend it has not
created yet). That file is gitignored. See [Backing up and recovering local
state](#backing-up-and-recovering-local-state).

**Cost:** a few cents a month (one LRS storage account holding kilobytes).
Managed identities, role assignments and locks are free.

## Prerequisites

- Terraform `>= 1.10` and the Azure CLI (`az`), both current.
- An account with **Owner** on the target subscription (or Contributor plus
  Role Based Access Control Administrator). Owner is needed here because
  bootstrap creates role assignments and locks. This is the only step that
  needs it; pipelines never get Owner.
- MFA on that account. Since Microsoft's mandatory MFA enforcement (phase 2),
  Azure CLI and Terraform need an MFA-backed sign-in for user accounts to
  create, change or delete resources. On a new tenant, a plain `az login` may
  not give you one: see [If apply fails with "without authenticating through
  MFA"](#if-apply-fails-with-without-authenticating-through-mfa).
  *Fast-changing: check the current enforcement scope in Microsoft docs.*
- The GitHub repository already exists (the federated credentials name it).

## Bash or PowerShell

Every command block below comes in two versions: **Bash** (Linux, macOS,
WSL, Git Bash, Azure Cloud Shell) and **PowerShell** (Windows Terminal,
PowerShell 5.1 or 7). Use one shell for the whole session. The differences
that matter here:

| Task | Bash | PowerShell |
|---|---|---|
| Set an environment variable | `export NAME="value"` | `$env:NAME = "value"` |
| Read an environment variable | `$NAME` | `$env:NAME` |
| Shell variable | `V=value` | `$V = "value"` |
| Capture command output | `"$(az ...)"` | `az ...` (assign directly) |
| Continue a long line | `\` at end of line | `` ` `` (backtick) at end of line |
| Make a folder / copy a file | `mkdir -p`, `cp` | `New-Item -ItemType Directory -Force`, `Copy-Item` |

PowerShell gotcha: quote Terraform arguments that contain `=` and a dot, for
example `"-var-file=../envs/markor-platform/bootstrap.tfvars"`. Windows
PowerShell 5.1 can otherwise split them at the dot and Terraform reports a
confusing "too many arguments" error. Quoting is harmless in PowerShell 7.

**Environment variables last only for the current terminal window.** Close
the window, or open a new tab, and `ARM_TENANT_ID` and `ARM_SUBSCRIPTION_ID`
are gone. Re-run step 1 in every new terminal before any `terraform` command.
That is deliberate: nothing tenant-specific is saved on disk or in your
profile.

**The GUID check** (`scripts/check-no-guids.sh`) is a Bash script. It runs
automatically on every pull request, so you do not have to run it yourself.
To run it locally on Windows, either use Git Bash (`bash scripts/check-no-guids.sh`)
or this PowerShell equivalent from the repository root:

```powershell
$guid = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
$hits = Get-ChildItem -Recurse -File -Include *.tf,*.tfvars,*.hcl,*.tfvars.example,*.hcl.example |
  Where-Object { $_.FullName -notmatch '[\\/](\.git|\.terraform)[\\/]' -and $_.Name -ne '.terraform.lock.hcl' } |
  Select-String -Pattern $guid |
  Where-Object { ($_.Line -replace '00000000-0000-0000-0000-000000000000', '') -match $guid }
if ($hits) { $hits; Write-Error "GUID found: use a variable, data source or ARM_* env var" } else { "check-no-guids: OK" }
```

## Run it

### 1. Sign in to the right tenant and subscription

Bash:

```sh
az login --tenant <your-tenant>.onmicrosoft.com
az account set --subscription "<subscription name>"
az account show --query "{tenant:tenantId, sub:name, user:user.name}" -o table   # check before you apply

export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
export ARM_TENANT_ID="$(az account show --query tenantId -o tsv)"
```

PowerShell:

```powershell
az login --tenant <your-tenant>.onmicrosoft.com
az account set --subscription "<subscription name>"
az account show --query "{tenant:tenantId, sub:name, user:user.name}" -o table   # check before you apply

$env:ARM_SUBSCRIPTION_ID = az account show --query id -o tsv
$env:ARM_TENANT_ID       = az account show --query tenantId -o tsv

# confirm both are set (each should print a value, not a blank line)
$env:ARM_SUBSCRIPTION_ID
$env:ARM_TENANT_ID
```

If a later `terraform apply` fails with a 401 that mentions MFA, sign in
again with the MFA step-up command in [If apply fails with "without
authenticating through MFA"](#if-apply-fails-with-without-authenticating-through-mfa)
and use that sign-in from then on.

IDs come from the environment, never from files. That is what lets the same
code deploy unchanged into a second tenant. Remember they vanish when the
terminal closes (see [Bash or PowerShell](#bash-or-powershell)).

### 2. Create your variables file

Run from the repository root.

Bash:

```sh
mkdir -p envs/markor-platform
cp bootstrap/terraform.tfvars.example envs/markor-platform/bootstrap.tfvars
# edit: env_key, location, github_owner, github_repo
```

PowerShell:

```powershell
New-Item -ItemType Directory -Force -Path envs\markor-platform | Out-Null
Copy-Item bootstrap\terraform.tfvars.example envs\markor-platform\bootstrap.tfvars
notepad envs\markor-platform\bootstrap.tfvars   # edit: env_key, location, github_owner, github_repo
```

`*.tfvars` is gitignored.

### 3. Init, plan, apply

Bash:

```sh
cd bootstrap
terraform init                      # verifies provider checksums against .terraform.lock.hcl
terraform plan -var-file=../envs/markor-platform/bootstrap.tfvars -out=bootstrap.tfplan
# read the plan: 1 RG, 1 storage account, 1 container, 1 lock, 2 identities,
# 2 federated credentials, 6 role assignments, 1 random_string, 1 local_file
terraform apply bootstrap.tfplan
terraform output
```

PowerShell:

```powershell
cd bootstrap
terraform init                      # verifies provider checksums against .terraform.lock.hcl
terraform plan "-var-file=../envs/markor-platform/bootstrap.tfvars" "-out=bootstrap.tfplan"
# read the plan: 1 RG, 1 storage account, 1 container, 1 lock, 2 identities,
# 2 federated credentials, 6 role assignments, 1 random_string, 1 local_file
terraform apply bootstrap.tfplan
terraform output
```

If `terraform plan` fails with "subscription ID could not be determined" or
similar, the `ARM_*` variables are missing: you are probably in a new
terminal. Go back to step 1.

If `terraform apply` fails with a 401 mentioning MFA, see the next section.

Role assignments can take a few minutes to propagate. If the next root's
`terraform init` gets a 403 on the state container, wait and retry.

### If apply fails with "without authenticating through MFA"

**Symptom.** `terraform plan` works, but `terraform apply` fails on the first
resource with an HTTP 401 whose message says the request was made "without
authenticating through MFA" (or similar wording about multifactor
authentication being required for this operation).

**Why.** Microsoft's mandatory MFA for Azure (phase 2) is enforced at Azure
Resource Manager, per operation: reads are allowed without MFA, but create,
update and delete calls from a *user* sign-in need a token that proves MFA
happened. `plan` only reads, so it passes; `apply` writes, so it is refused.
Think of a firewall that permits GET but requires step-up authentication for
anything that changes state: the session is valid, it is just not trusted
enough for that action.

The catch is that the token you got from `az login` may not carry the MFA
claim at all. On a new tenant with security defaults enabled, we saw a plain
`az login` succeed on password alone (security defaults let Microsoft decide
when to prompt, and it did not prompt). Signing out and in again the same way
gives you the same weak token.

**Fix.** Sign in again and explicitly ask for an MFA-backed token for Azure
management. The `--claims-challenge` value is not a secret and is the same
for everyone: it is base64 for `{"access_token":{"acrs":{"essential":true,"values":["p1"]}}}`,
a request that the token carry the MFA claim. Entra then forces the MFA prompt.

Bash:

```sh
az logout
az login --tenant "$ARM_TENANT_ID" \
  --scope "https://management.core.windows.net//.default" \
  --claims-challenge "eyJhY2Nlc3NfdG9rZW4iOnsiYWNycyI6eyJlc3NlbnRpYWwiOnRydWUsInZhbHVlcyI6WyJwMSJdfX19"
az account set --subscription "<subscription name>"
```

PowerShell:

```powershell
az logout
az login --tenant $env:ARM_TENANT_ID `
  --scope "https://management.core.windows.net//.default" `
  --claims-challenge "eyJhY2Nlc3NfdG9rZW4iOnsiYWNycyI6eyJlc3NlbnRpYWwiOnRydWUsInZhbHVlcyI6WyJwMSJdfX19"
az account set --subscription "<subscription name>"
```

Notes:

- The double slash in `management.core.windows.net//.default` is correct.
- This uses `ARM_TENANT_ID`, so run it in the same terminal where step 1 set
  it. In a brand-new terminal, use `--tenant <your-tenant>.onmicrosoft.com`
  instead, then set the `ARM_*` variables as in step 1.
- Complete the MFA prompt in the browser (Authenticator push, passkey and so
  on). If no prompt appears, the account has no MFA method registered: fix
  that first.
- For any session that will apply, use this sign-in **instead of** the plain
  `az login` in step 1, until Conditional Access (below) is in place.
- Newer Azure CLI versions may print this exact command in the error text.
  Use the one they print if it differs.

**Then plan again.** The saved `bootstrap.tfplan` from the failed run is
stale: part of the apply may have happened, or Terraform will refuse to use
it. Do not re-apply it. Run `terraform plan ... "-out=bootstrap.tfplan"`
again, read it, then `terraform apply bootstrap.tfplan`.

**The proper fix (Stage 4).** This command is a workaround on your side of
the connection. The real control is a Conditional Access policy that
*requires* MFA for the Windows Azure Service Management API, so every admin
sign-in is MFA-backed and no one has to remember a flag. Conditional Access
needs Entra ID P1 or P2; this project adds it with the P2 trial in Stage 4.
Pipelines are not affected at all: they sign in as managed identities through
GitHub OIDC, and workload identities are out of scope for mandatory MFA.

*Fast-changing: mandatory MFA scope, dates, error wording and Azure CLI
behaviour change often. Re-verify against Microsoft Learn: "Planning for
mandatory multifactor authentication for Azure and other admin portals" and
"Sign in to Azure CLI with multifactor authentication". Last checked
December 2026.*

### 4. Use the backend from other roots

Each later root declares its own state key:

```hcl
terraform {
  backend "azurerm" {
    key = "foundation.tfstate"
  }
}
```

and is initialised with the generated file:

```sh
terraform init -backend-config=../envs/markor-platform/backend.hcl
```

```powershell
terraform init "-backend-config=../envs/markor-platform/backend.hcl"
```

### 5. Wire up GitHub (when we add pipelines)

1. Create a GitHub **environment** named exactly the `env_key`
   (`markor-platform`). Add yourself as a **required reviewer** and restrict
   **deployment branches** to `main`. The apply identity trusts any job that
   claims this environment, so these protection rules *are* the control.
2. Add environment **variables** (not secrets, they are identifiers):
   `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID`, `ARM_CLIENT_ID` (apply identity),
   and the backend names from `terraform output`.
3. Add repository variables for pull request plans with the plan identity's
   client ID.
4. Workflows need `permissions: id-token: write` only on the jobs that sign in
   to Azure.

## Delegated role assignment

Later roots need to create role assignments (Key Vault in RBAC mode, registry
pulls, one managed identity per agent). Contributor cannot do that. Owner or
User Access Administrator could, but a pipeline that can grant Owner *is*
Owner. So the apply identity gets **Role Based Access Control
Administrator** with an Azure ABAC **condition** that Azure Resource Manager
checks on every role assignment create and delete. It may only:

- assign roles on the allow-list `apply_assignable_roles` (default: Reader,
  Key Vault Secrets User, AcrPull, Monitoring Metrics Publisher), never Owner, Contributor, User Access Administrator or RBAC
  Administrator;
- assign them to **service principals** (managed identities), never to users
  or groups;
- assign them to anyone **except** the plan and apply identities themselves.

Deletes follow the same rules, so the pipeline cannot remove a human's Owner
assignment. The reasoning per role, and what the condition does not cover
(scope), is in `bootstrap/rbac-delegation.tf`.

Every role assignment in later roots should set `principal_type =
"ServicePrincipal"` so the request carries the principal type the condition
checks. Without it, expect the request to be refused.

To change the allow-list, set `apply_assignable_roles` in your tfvars and
re-run plan and apply here, as a human Owner. Add a role in the same pull
request that first needs it. Terraform refuses (at plan time) any role whose
permissions include `*` or role assignment or role definition writes.

*Fast-changing: role assignment conditions, their attributes and built-in role
names. Check "Delegate Azure role assignment management to others with
conditions" in Microsoft Learn before changing the condition.*

## Re-applying after a change to bootstrap/

Bootstrap is run by hand, so when a pull request changes `bootstrap/` you
re-run it yourself after merging: pull `main`, do [step 1](#1-sign-in-to-the-right-tenant-and-subscription)
(sign-in and `ARM_*` variables), then plan, read the plan, apply, and take a
fresh [state backup](#backing-up-and-recovering-local-state). The plan should
only show the change the pull request describes. If it wants to destroy or
replace anything you did not expect, stop.

## Backing up and recovering local state

The bootstrap state holds no secrets (no keys, no passwords: the identities
have none). Losing it does not lose any Azure resources, only Terraform's
memory of them.

**Backup (recommended):** after each apply, copy it into the container it
created, using your Entra sign-in. Run from `bootstrap/`.

Bash:

```sh
ENV_KEY=markor-platform
az storage blob upload --auth-mode login \
  --account-name "$(terraform output -raw storage_account_name)" \
  --container-name tfstate --name "bootstrap/${ENV_KEY}.tfstate" \
  --file terraform.tfstate --overwrite
```

PowerShell (the backtick at the end of a line continues it, like `\` in Bash;
nothing may follow it, not even a space):

```powershell
$ENV_KEY = "markor-platform"
az storage blob upload --auth-mode login `
  --account-name (terraform output -raw storage_account_name) `
  --container-name tfstate --name "bootstrap/$ENV_KEY.tfstate" `
  --file terraform.tfstate --overwrite
```

**Recovery with `terraform import`:** if the local file is gone and there is
no backup, re-adopt the existing resources. Get IDs from the portal or
`az resource list -g rg-tfstate-<env_key> -o table` and
`az role assignment list --all --assignee <principal-id> -o table`.
Pass them on the command line; never commit them. Run from `bootstrap/`.

Bash:

```sh
V=-var-file=../envs/markor-platform/bootstrap.tfvars
RG_ID=$(az group show -n rg-tfstate-markor-platform --query id -o tsv)
SA=$(az storage account list -g rg-tfstate-markor-platform --query "[0].name" -o tsv)

terraform import $V random_string.suffix "${SA: -4}"   # last 4 chars; ignore_changes keeps this from forcing a new account
terraform import $V azurerm_resource_group.tfstate "$RG_ID"
terraform import $V azurerm_storage_account.tfstate "$RG_ID/providers/Microsoft.Storage/storageAccounts/$SA"
terraform import $V azurerm_storage_container.tfstate "$RG_ID/providers/Microsoft.Storage/storageAccounts/$SA/blobServices/default/containers/tfstate"
terraform import $V azurerm_management_lock.tfstate "$RG_ID/providers/Microsoft.Authorization/locks/lock-tfstate-markor-platform"
terraform import $V azurerm_user_assigned_identity.plan  "$RG_ID/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-tf-plan-markor-platform"
terraform import $V azurerm_user_assigned_identity.apply "$RG_ID/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-tf-apply-markor-platform"
terraform import $V azurerm_federated_identity_credential.plan  "$RG_ID/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-tf-plan-markor-platform/federatedIdentityCredentials/github-pull-request"
terraform import $V azurerm_federated_identity_credential.apply "$RG_ID/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-tf-apply-markor-platform/federatedIdentityCredentials/github-environment-markor-platform"
# role assignments: use the full ID from `az role assignment list` for each of
# plan_reader, plan_state, apply_contributor, apply_state, apply_rbac_admin, operator_state
terraform plan $V   # should show only the local_file to create, nothing to destroy
```

PowerShell (a variable holding one argument is passed as one argument, so `$V`
needs no extra quoting when used):

```powershell
$V     = "-var-file=../envs/markor-platform/bootstrap.tfvars"
$RG_ID = az group show -n rg-tfstate-markor-platform --query id -o tsv
$SA    = az storage account list -g rg-tfstate-markor-platform --query "[0].name" -o tsv
$MI    = "$RG_ID/providers/Microsoft.ManagedIdentity/userAssignedIdentities"

terraform import $V random_string.suffix ($SA.Substring($SA.Length - 4))   # last 4 chars
terraform import $V azurerm_resource_group.tfstate $RG_ID
terraform import $V azurerm_storage_account.tfstate "$RG_ID/providers/Microsoft.Storage/storageAccounts/$SA"
terraform import $V azurerm_storage_container.tfstate "$RG_ID/providers/Microsoft.Storage/storageAccounts/$SA/blobServices/default/containers/tfstate"
terraform import $V azurerm_management_lock.tfstate "$RG_ID/providers/Microsoft.Authorization/locks/lock-tfstate-markor-platform"
terraform import $V azurerm_user_assigned_identity.plan  "$MI/id-tf-plan-markor-platform"
terraform import $V azurerm_user_assigned_identity.apply "$MI/id-tf-apply-markor-platform"
terraform import $V azurerm_federated_identity_credential.plan  "$MI/id-tf-plan-markor-platform/federatedIdentityCredentials/github-pull-request"
terraform import $V azurerm_federated_identity_credential.apply "$MI/id-tf-apply-markor-platform/federatedIdentityCredentials/github-environment-markor-platform"
# role assignments: use the full ID from `az role assignment list` for each of
# plan_reader, plan_state, apply_contributor, apply_state, apply_rbac_admin, operator_state
terraform plan $V   # should show only the local_file to create, nothing to destroy
```

*Fast-changing: import ID formats follow the provider version. Check the
Import section at the bottom of each resource's page in the azurerm docs.*

If `plan` after import wants to **replace** the storage account, stop: a
replacement deletes all state. Fix the mismatch first.

## Destroy order

State storage must outlive everything that keeps state in it.

1. Destroy every other root, newest first (workloads, then foundation), each
   with `terraform destroy` while its backend still exists.
2. Then destroy bootstrap:
   ```sh
   cd bootstrap
   terraform destroy -var-file=../envs/markor-platform/bootstrap.tfvars
   ```
   PowerShell:
   ```powershell
   cd bootstrap
   terraform destroy "-var-file=../envs/markor-platform/bootstrap.tfvars"
   ```
   Terraform removes the delete lock first (it depends on everything else),
   then the role assignments, identities, container, account and group.
3. Optional: delete the GitHub environment and its variables.

A deleted storage account can sometimes be recovered for a short time through
Azure support or the portal's recover option. Do not rely on it.

## Exam tie-in (SC-500)

- Storage security: secure transfer, minimum TLS, disabling Shared Key,
  anonymous access, data-plane RBAC, soft delete and versioning.
- Identity: managed identities, workload identity federation, Azure RBAC
  scope and the control-plane vs data-plane split.
- Authentication: mandatory MFA for Azure management, claims challenges,
  and why Conditional Access beats security defaults for admin sign-ins.
- Governance: resource locks and why they complement RBAC.
- Delegated access management: Role Based Access Control Administrator with
  role assignment conditions (Azure ABAC) instead of Owner or User Access
  Administrator.
