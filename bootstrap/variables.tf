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
  description = "Azure region for the state resources. Example: canadacentral."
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
