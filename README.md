# secure-agentic-platform
secure-agentic-platform

Public, open-source reference for a secure agentic AI platform on Azure, built
with Terraform and hardened in stages.

## Layout

| Path | What |
|---|---|
| `bootstrap/` | Per-tenant Terraform state storage and GitHub OIDC deployment identities. Run once by hand. See [docs/bootstrap.md](docs/bootstrap.md) |
| `envs/` | Per-environment settings (generated, mostly gitignored). See [envs/README.md](envs/README.md) |
| `scripts/` | Guardrail scripts used locally and in CI |
