# -----------------------------------------------------------------------------
# Inputs
#
# Anything that differs between tenants has no default, so Terraform refuses to
# run until you say which environment you mean. This prevents the classic
# "applied to the wrong tenant" mistake. Real values go in a local, gitignored
# *.tfvars file; terraform.tfvars.example shows the shape.
# -----------------------------------------------------------------------------

variable "env_key" {
  description = "Short environment key, used in every resource name. Example: markor-platform."
  type        = string

  validation {
    # Lowercase letters, digits and single hyphens; must start with a letter
    # and not end with a hyphen. Keeps names valid for every Azure resource
    # type we use and for the GitHub environment name.
    condition     = can(regex("^[a-z][a-z0-9]*(-[a-z0-9]+)*$", var.env_key))
    error_message = "env_key must be lowercase letters, digits and hyphens, start with a letter, and not start or end with a hyphen."
  }

  validation {
    # The storage account name is sttf + env_key without hyphens + 4 chars and
    # Azure caps it at 24. This catches it at plan time with a clear message.
    condition     = length("sttf${replace(var.env_key, "-", "")}") + 4 <= 24
    error_message = "env_key is too long: 'sttf' + env_key without hyphens + 4 random characters must be at most 24 characters."
  }
}

variable "location" {
  description = "Azure region for the state resources. Example: eastus2."
  type        = string
}

variable "github_owner" {
  description = "GitHub user or organisation that owns the repository trusted for OIDC sign-in."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository name trusted for OIDC sign-in."
  type        = string
}

variable "tags" {
  description = "Extra tags merged onto every resource."
  type        = map(string)
  default     = {}
}

variable "apply_assignable_roles" {
  description = <<-EOT
    Built-in or custom role names the apply identity may assign, and only to
    service principals (managed identities) other than the two pipeline
    identities. See rbac-delegation.tf for why each default is here. Add a
    role only in the pull request that first needs it.
  EOT
  type        = list(string)
  default = [
    "Reader",
    "Cost Management Reader",
    "Key Vault Secrets User",
    "AcrPull",
    "Monitoring Metrics Publisher",
  ]

  validation {
    condition     = length(var.apply_assignable_roles) > 0 && length(var.apply_assignable_roles) == length(distinct(var.apply_assignable_roles))
    error_message = "apply_assignable_roles must list at least one role, each once."
  }

  validation {
    # Fast, readable guard on the obvious names. rbac-delegation.tf also checks
    # each role's actual permissions, which catches renamed or custom roles.
    condition = length(setintersection(
      [for r in var.apply_assignable_roles : lower(r)],
      ["owner", "contributor", "user access administrator", "role based access control administrator"],
    )) == 0
    error_message = "apply_assignable_roles must never include Owner, Contributor, User Access Administrator or Role Based Access Control Administrator."
  }
}
