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
| Managed identity | `id-tf-apply-<env_key>` | Used by environment-gated applies. Contributor on the subscription |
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
  Azure CLI and Terraform sign-ins for user accounts require it.
  *Fast-changing: check the current enforcement scope in Microsoft docs.*
- The GitHub repository already exists (the federated credentials name it).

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
$env:ARM_SUBSCRIPTION_ID = az account show --query id -o tsv
$env:ARM_TENANT_ID       = az account show --query tenantId -o tsv
```

IDs come from the environment, never from files. That is what lets the same
code deploy unchanged into a second tenant.

### 2. Create your variables file

```sh
mkdir -p envs/markor-platform
cp bootstrap/terraform.tfvars.example envs/markor-platform/bootstrap.tfvars
# edit: env_key, location, github_owner, github_repo
```

`*.tfvars` is gitignored.

### 3. Init, plan, apply

```sh
cd bootstrap
terraform init                      # verifies provider checksums against .terraform.lock.hcl
terraform plan -var-file=../envs/markor-platform/bootstrap.tfvars -out=bootstrap.tfplan
# read the plan: 1 RG, 1 storage account, 1 container, 1 lock, 2 identities,
# 2 federated credentials, 5 role assignments, 1 random_string, 1 local_file
terraform apply bootstrap.tfplan
terraform output
```

Role assignments can take a few minutes to propagate. If the next root's
`terraform init` gets a 403 on the state container, wait and retry.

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

## Backing up and recovering local state

The bootstrap state holds no secrets (no keys, no passwords: the identities
have none). Losing it does not lose any Azure resources, only Terraform's
memory of them.

**Backup (recommended):** after each apply, copy it into the container it
created, using your Entra sign-in:

```sh
az storage blob upload --auth-mode login \
  --account-name "$(terraform output -raw storage_account_name)" \
  --container-name tfstate --name "bootstrap/${ENV_KEY}.tfstate" \
  --file terraform.tfstate --overwrite
```

**Recovery with `terraform import`:** if the local file is gone and there is
no backup, re-adopt the existing resources. Get IDs from the portal or
`az resource list -g rg-tfstate-<env_key> -o table` and
`az role assignment list --all --assignee <principal-id> -o table`.
Pass them on the command line; never commit them.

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
# plan_reader, plan_state, apply_contributor, apply_state, operator_state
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
- Governance: resource locks and why they complement RBAC.
