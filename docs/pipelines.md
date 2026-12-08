# Pipelines: Terraform plan and apply with GitHub Actions

Two workflows deploy every Terraform root except `bootstrap/` (which you run
by hand, because it creates the identities the pipelines use).

| Workflow | Runs on | Azure identity | Can change Azure? |
|---|---|---|---|
| `terraform-plan` | every pull request | `id-tf-plan-<env>` (Reader + state blob) | No |
| `terraform-apply` | push to `main` that touches Terraform, or **Run workflow** | `id-tf-apply-<env>` (Contributor + conditioned RBAC Administrator) | Yes, after you approve |

`guardrails` (the GUID check) keeps running alongside them.

**Setting up for the first time? Go straight to [One-time setup](#one-time-setup-click-by-click).** The rest of this page explains the design and is reference.

## One-time setup (click by click)

Do these in order. Steps 1 to 4 happen **before** you merge this pull
request, so the pull request itself proves the plan identity works.

### 1. Re-apply bootstrap with the GitHub IDs

Why: this repository was created after 15 July 2026, so GitHub's OIDC
tokens carry *immutable* subjects that include numeric IDs:
`repo:umar-consult@<owner-id>/secure-agentic-platform@<repo-id>:pull_request`.
The federated credentials bootstrap created use the old name-only form and
would never match. IDs cannot be recycled the way names can, so this is also
the safer form.

In PowerShell, from your clone (`C:\Users\umark\...\secure-agentic-platform`):

```powershell
git fetch origin
git switch claude/project-thread-b20rve
git pull   # already on the branch? this picks up the latest version of this guide

# Your GitHub IDs (public information, not secrets)
Invoke-RestMethod https://api.github.com/repos/umar-consult/secure-agentic-platform |
  Select-Object id, @{n='owner_id'; e={$_.owner.id}}

notepad envs\markor-platform\bootstrap.tfvars
```

Add two lines to the file, with the numbers printed above (quotes included):

```hcl
github_owner_id = "<owner_id>"
github_repo_id  = "<id>"
```

Then the usual sign-in (MFA step-up, see `docs/bootstrap.md`), and:

```powershell
cd bootstrap
terraform plan "-var-file=../envs/markor-platform/bootstrap.tfvars" "-out=bootstrap.tfplan"
```

Expect **0 to add, 2 to change, 0 to destroy**: the two
`azurerm_federated_identity_credential` subjects, updated in place, plus a
new output. Anything else: stop and ask. Then:

```powershell
terraform apply bootstrap.tfplan
```

and take a fresh state backup (see `docs/bootstrap.md`).

### 2. Create the `TF_ENVIRONMENTS` variable

Still in `bootstrap`, copy the value to the clipboard:

```powershell
"[" + (terraform output -raw github_environment_json) + "]" | Set-Clipboard
```

It is one line of JSON with eight fields: `env`, `tenant_id`,
`subscription_id`, `plan_client_id`, `apply_client_id`,
`state_resource_group`, `state_storage_account`, `state_container`.

On GitHub:

1. Open the repository, click **Settings** (top tab bar).
2. Left menu: **Secrets and variables**, then **Actions**.
3. Click the **Variables** tab (not Secrets).
4. Click **New repository variable**.
5. Name: `TF_ENVIRONMENTS`. Value: paste (Ctrl+V). Click **Add variable**.

Why a variable and not a secret: these are identifiers, not credentials.
There is no secret anywhere in this design; the trust is in the federated
credential subject. Putting identifiers in secrets would only hide a
misconfiguration. Masking in the logs (above) handles the reconnaissance
concern.

Why a repository variable and not environment variables: the plan job must
not declare a GitHub environment (that would change its OIDC subject to
`...:environment:...`), so it cannot read environment variables. One variable
read by both workflows is one source of truth.

### 3. Tighten Actions settings

1. **Settings**, left menu **Actions**, then **General**.
2. *Fork pull request workflows from outside collaborators*: choose
   **Require approval for all external contributors**. Fork code then never
   runs, even static checks, until you click approve.
3. *Workflow permissions*: **Read repository contents and packages
   permissions**, and leave **Allow GitHub Actions to create and approve pull
   requests** unticked. Each workflow already asks for less, but the default
   should be low too.
4. Click **Save** in each section you changed.

And check the environment: **Settings**, **Environments**,
**markor-platform**. **Allow administrators to bypass configured protection
rules** should be unticked (the apply preflight warns if it is not).

### 4. Re-run the checks on this pull request

Open the pull request, click the **Checks** tab, choose **terraform-plan**,
then **Re-run all jobs**. In `plan (markor-platform)`, open **Check Azure
sign-in (plan identity)**. You should see the token claims, with a `sub`
ending in `:pull_request`, then two `OK:` lines (control plane and data
plane). If it fails, see Troubleshooting.

### 5. Require the checks in the ruleset

Checks can only be picked once they have run at least once, which step 4 did.

1. **Settings**, left menu **Rules**, then **Rulesets**, then
   **protect-main**.
2. Tick **Require status checks to pass**. Tick **Require branches to be up
   to date before merging**.
3. Click **Add checks**, type and select `no-guids`, then
   `terraform plan result`.
4. Click **Save changes**.

Require `terraform plan result` rather than `plan (markor-platform)`: the
latter is one check per environment, so adding markor-customer would need a
ruleset change, and on a pull request where planning is skipped on purpose
(a fork, or no `TF_ENVIRONMENTS` yet) the per-environment check never
appears and the pull request would wait for it forever.

### 6. Merge, then test the apply identity

1. Merge the pull request (**Squash and merge** or **Merge pull request**).
   Nothing asks for approval: there is no root to apply yet.
2. Back on your machine: `git switch main`, then `git pull`.
3. On GitHub: **Actions** tab, **terraform-apply** in the left list,
   **Run workflow** (right), branch `main`, **Run workflow**.
4. The run shows **Waiting**: click **Review deployments**, tick
   markor-platform, **Approve and deploy**.
5. In `apply (markor-platform)`, **Check Azure sign-in (apply identity)**
   should show a `sub` ending in `:environment:markor-platform` and two `OK:`
   lines.

## Troubleshooting

| Symptom | Meaning | Fix |
|---|---|---|
| `AADSTS700213` or `AADSTS70021` "No matching federated identity record" | The `sub` GitHub sent is not the subject on the identity | Compare the `sub` the check printed with the federated credential (Portal: managed identity, **Federated credentials**). Usually the IDs in `bootstrap.tfvars`, or bootstrap not re-applied |
| Control plane HTTP 403 | Signed in, but no Reader/Contributor on the subscription | Re-apply bootstrap; role assignments can take a few minutes to apply |
| Data plane HTTP 403 | No Storage Blob Data Contributor on the container | Same |
| `No OIDC token available` | Job lacks `id-token: write`, or it is a fork pull request | Expected for forks |
| `GitHub environment '...' does not exist` | The preflight stopped GitHub auto-creating an unprotected environment | Create the environment first |
| Plan waits then fails on a state lock | A previous run died holding the lease | `terraform force-unlock <id>` locally, after checking no run is active |

## How it works, in network terms

Think of the pipeline as a change-management flow on a firewall estate:

1. **Pull request = change request.** `terraform-plan` computes the diff
   with a read-only identity. Like `show | compare` on a candidate config: it
   reads the running config but cannot commit.
2. **Merge to main = change approved for the window.** The ruleset
   `protect-main` means code reaches `main` only through a pull request whose
   checks passed.
3. **Environment approval = the person with commit rights presses commit.**
   The apply job declares `environment: markor-platform`. GitHub holds it
   until a required reviewer (you) approves, and only from `main`.
4. **OIDC = 802.1X with certificates instead of a shared key.** Neither
   workflow holds a password or client secret. GitHub signs a short-lived
   token that says "repo X, pull request" or "repo X, environment Y". Entra ID
   matches that *subject* against the federated credential on each managed
   identity and hands back an Azure token for about an hour. The plan
   identity trusts only `...:pull_request`; the apply identity trusts only
   `...:environment:markor-platform`. A pull request cannot become the apply
   identity because GitHub will not put an environment in its token unless the
   job passes the environment's rules.

### What runs, step by step

**terraform-plan** (pull requests)

| Job (check name) | Token permissions | What it does |
|---|---|---|
| `setup` | read code | Reads `.github/terraform-roots.txt` and the `TF_ENVIRONMENTS` variable, validates them, decides what to plan. Prints no IDs. |
| `fmt, validate, test` | read code | `terraform fmt -check`, `validate` and the offline `terraform test` for `bootstrap/` and every root. No Azure access at all. |
| `plan (<env>)` | read code, **id-token** | One per environment. Masks every ID, checks the Azure sign-in (below), then `terraform plan` per root. |
| `terraform plan result` | none | One stable check name for the ruleset, whatever the number of environments. Fails if any job above failed. |

**terraform-apply** (main)

| Job | Token permissions | What it does |
|---|---|---|
| `setup and preflight` | read code, **read Actions settings** | Same config check, then refuses to continue if a GitHub environment is missing, has no required reviewer, or allows a branch other than `main`. |
| `apply (<env>)` | read code, **id-token** | Waits for your approval. Then sign-in check, `terraform plan`, and `terraform apply` of that exact saved plan, root by root in the order of `terraform-roots.txt`. |

### Until the first root exists

`.github/terraform-roots.txt` lists `foundation`, which arrives in step 6.
Until then:

- Every pull request still runs `fmt, validate, test` (on `bootstrap/`) and,
  once `TF_ENVIRONMENTS` is set, `plan (<env>)` signs in and checks access to
  the subscription and the state container, then says "no roots yet". So the
  identity chain is proven before any infrastructure depends on it.
- A push to `main` does not ask you for an approval (there is nothing to
  apply). **Run workflow** does: it runs the sign-in check with the apply
  identity. That is how to test it now.

### Adding markor-customer later (no code change)

1. Run `bootstrap/` in the customer tenant (`env_key = "markor-customer"`).
2. Create the GitHub environment `markor-customer` exactly like
   `markor-platform`.
3. Add its entry to `TF_ENVIRONMENTS` (an array, so it becomes
   `[{...platform...},{...customer...}]`).

Every pull request then plans both, and every apply asks for two approvals,
one per environment. Different tenant, different identities, same code: the
workflow never knows a tenant ID until it reads the variable.

## Security decisions you should be able to defend

- **Public logs.** Actions logs, job summaries and artifacts of a public
  repo are readable by anyone. So:
  - Every ID is registered with `::add-mask::` before anything else runs, and
    shows as `***` in any later log line (including Azure error messages and
    resource IDs).
  - The full plan is never printed and the plan file is never uploaded. The
    job summary lists only resource addresses and actions (`create`,
    `update`, `delete`). A plan contains attribute values (names, CIDRs, email
    addresses, sometimes secrets). **Read the full plan locally** before you
    approve an apply (see [Reading the full plan locally](#reading-the-full-plan-locally)).
  - The state storage account name is masked too (see `envs/README.md`).
- **Forks.** The workflow uses `pull_request`, never `pull_request_target`
  (which runs fork code with the base repository's privileges, a well-known
  way public repos lose credentials). GitHub gives fork pull requests no OIDC
  token, and `setup` skips their plan explicitly, so the check still
  reports. Fork code still gets static checks.
- **Who can get the plan identity.** Anyone who can push a branch to this
  repo (today, only you) can open a pull request and run arbitrary code as the
  plan identity, for example through an `external` data source. That identity
  can read the whole subscription and write the state blobs (it must take the
  state lock). Accepted for Stage 1; Stage 4 revisits it (split read-only
  state access, private endpoint, self-hosted runner).
- **No third-party actions.** Not even `actions/checkout`: code is fetched
  with `git`, Terraform is downloaded and checked against a pinned SHA-256
  (`scripts/ci/install-terraform.sh`), and Azure sign-in is done by Terraform
  itself (`ARM_USE_OIDC=true`) and by `curl` in the sign-in check. Every
  action you add is someone else's code running next to your Azure token;
  if one is ever needed, pin it to a full commit SHA.
- **Least-privilege tokens.** `permissions: {}` at the top of each workflow
  (default deny), then each job asks for only what it needs. Only the two
  jobs that sign in to Azure get `id-token: write`.
- **Script injection.** No `${{ }}` expression is pasted into a shell script;
  values travel through environment variables and are validated.
- **Approve what you reviewed.** The apply job re-plans against the current
  state. If Azure drifted since the pull request, the apply plan can differ
  from the one you reviewed. The job summary of the apply run lists what it
  is about to change, but it is shown after you approve. Tick **Require
  branches to be up to date before merging** in the ruleset (below) so the
  pull request plan always reflects `main`.

## Reading the full plan locally

**Only once the `foundation` root exists (Stage 1, step 6). Skip this
section until then: there is no `foundation` folder yet.**

From the repository root, after the [per-terminal sign-in](bootstrap.md#1-sign-in-to-the-right-tenant-and-subscription):

```powershell
cd foundation
terraform init "-backend-config=../envs/markor-platform/backend.hcl"
terraform plan "-var=env_key=markor-platform"
```

Your own account needs Storage Blob Data Contributor on the state container
(bootstrap gave you that) and read access to the subscription.

## FAST-CHANGING: verify against current docs

- GitHub OIDC subject format (immutable subjects since July 2026, custom
  subject templates): GitHub's OpenID Connect reference, and Microsoft Learn,
  "workload identities github immutable subjects".
- Azure federated identity credentials: limits (20 per identity), and
  *flexible* federated credentials with pattern matching (preview features
  move quickly).
- GitHub environments: protection rule options, the admin bypass setting,
  and the REST fields the preflight reads (`protection_rules`,
  `deployment_branch_policy`, `can_admins_bypass`).
- Whether GitHub issues OIDC tokens to fork pull requests (it does not
  today) and the fork approval settings.
- Terraform: `ARM_USE_OIDC` and backend OIDC settings in the azurerm provider
  version we pin.

## Exam tie-in (SC-500)

- Workload identity federation and managed identities for automation, with
  no stored credentials.
- Separation of duties between read-only and write identities; Azure RBAC
  scope.
- Securing DevOps pipelines: protected environments, required reviewers,
  branch protection, least-privilege job tokens, supply-chain pinning.
- Information protection in logs: masking identifiers, not publishing plans.
