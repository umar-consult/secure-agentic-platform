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

# GitHub's numeric IDs for the owner and repository. Not secrets (anyone can
# read them from the public API) and not GUIDs.
#
# Why they are needed: repositories created, renamed or transferred on
# github.com after 15 July 2026 get "immutable" OIDC subject claims, which
# carry these IDs next to the names, for example
#   repo:octo-owner@123/octo-repo@456:pull_request
# A name can be recycled (delete the repo or account, someone else registers
# the same name); an ID cannot. Trusting the ID is the difference between an
# ACL on a hostname and an ACL on a certificate fingerprint.
#
# Get them with:
#   (Invoke-RestMethod https://api.github.com/repos/<owner>/<repo>) | Select-Object id, @{n='owner_id';e={$_.owner.id}}
# or in bash:
#   curl -s https://api.github.com/repos/<owner>/<repo> | jq '{id, owner_id: .owner.id}'
#
# FAST-CHANGING: verify the subject format in GitHub's OIDC reference. Set
# both to null only for an older repository that still uses name-only
# subjects (and plan to opt it in to immutable subjects).
variable "github_owner_id" {
  description = "Numeric ID of the GitHub owner (user or organisation). Used in the immutable OIDC subject."
  type        = string
  nullable    = true

  validation {
    condition     = var.github_owner_id == null || can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "github_owner_id must be the numeric owner ID from the GitHub API (digits only), or null."
  }
}

variable "github_repo_id" {
  description = "Numeric ID of the GitHub repository. Used in the immutable OIDC subject."
  type        = string
  nullable    = true

  validation {
    condition     = var.github_repo_id == null || can(regex("^[0-9]+$", var.github_repo_id))
    error_message = "github_repo_id must be the numeric repository ID from the GitHub API (digits only), or null."
  }

  validation {
    condition     = (var.github_repo_id == null) == (var.github_owner_id == null)
    error_message = "Set both github_owner_id and github_repo_id, or neither."
  }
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
