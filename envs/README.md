# envs/

One folder per environment (one environment = one Entra tenant + one subscription):

| env_key           | What it is                                        |
|-------------------|---------------------------------------------------|
| `markor-platform` | The platform tenant where the project is built    |
| `markor-customer` | The mock customer tenant (added at end of Stage 1) |

`bootstrap/` writes `envs/<env_key>/backend.hcl` with the names of that
environment's state storage. Other Terraform roots use it like this:

```sh
terraform init -backend-config=../envs/markor-platform/backend.hcl
```

Each root sets its own `key` (state blob name) in its own `backend "azurerm"`
block, so roots never overwrite each other's state.

## Why `backend.hcl` is gitignored

The file holds no secrets: just a resource group, storage account and container
name. It is still kept out of git because:

1. **Forks must deploy unchanged.** Anyone cloning this repo creates their own
   state account with its own random suffix. A committed file would point their
   `terraform init` at our account (which would then fail on authorisation),
   and every fork would carry tenant-specific noise.
2. **Less reconnaissance for free.** In Stage 1 the state account keeps a
   public endpoint (protected by Entra ID only). Its name is a DNS label under
   `blob.core.windows.net`. Publishing it does not grant access, but there is no
   reason to hand out a target list. Same instinct as not publishing your
   management IP plan.
3. **CI has its own source.** GitHub Actions reads the same values from the
   `TF_ENVIRONMENTS` repository *variable* (not a secret: they are
   identifiers), set from `terraform output -raw github_environment_json` in
   bootstrap. See [docs/pipelines.md](../docs/pipelines.md).

If the file is lost, re-create it with `terraform apply` in `bootstrap/` (it is
just a `local_file`), or read the names from `terraform output` there.

`backend.hcl.example` shows the shape.
