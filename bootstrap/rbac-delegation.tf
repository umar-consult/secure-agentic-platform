# -----------------------------------------------------------------------------
# Delegated role assignment: "RBAC Administrator, but only for these roles,
# only for these principals"
#
# The problem: Contributor can build a Key Vault but cannot let anything read
# from it. Key Vault (RBAC mode), Container Apps pulling from a registry, and
# every per-agent managed identity in later stages all need role assignments,
# and creating one needs Microsoft.Authorization/roleAssignments/write.
#
# The classic answers are both bad:
#   - Owner or User Access Administrator on the pipeline identity. Whoever
#     controls the pipeline can then make anyone (including themselves) Owner.
#     A pipeline that can grant Owner IS Owner.
#   - Humans create every role assignment by hand. That breaks "Terraform
#     only" and "deploys unchanged into a second tenant".
#
# The answer here: Role Based Access Control Administrator (it can only manage
# role assignments; it cannot create resources or role definitions) plus an
# Azure ABAC condition evaluated by Azure Resource Manager on every
# roleAssignments/write and roleAssignments/delete request. The condition says
# the request is allowed only if ALL of these hold:
#
#   1. The role is on an allow-list (var.apply_assignable_roles), so never
#      Owner, Contributor, User Access Administrator or RBAC Administrator.
#   2. The principal type is ServicePrincipal (managed identities count as
#      service principals). No users and no groups: granting people access
#      stays a human decision, made by a human with their own MFA.
#   3. The principal is NOT one of the two pipeline identities. The apply
#      identity cannot widen its own rights, and cannot hand rights to the plan
#      identity, which runs unreviewed pull request code.
#
# The same rules apply to deletes (checked against the existing assignment),
# so the apply identity cannot remove anyone's Owner assignment or the
# break-glass account's access either.
#
# Network analogy: it is a firewall rule on the management plane of IAM
# itself. RBAC Administrator alone is "permit any to any on the rule base";
# the condition turns it into "permit source=pipeline, service=these four
# roles, destination=workload identities only, deny pipeline to itself". In
# zero trust terms: explicit, per-request policy evaluation with least
# privilege, instead of a trusted admin zone.
#
# SC-500 tie-in: Azure RBAC, role assignment conditions (Azure ABAC),
# delegating role assignment management, managed identities, least privilege.
#
# FAST-CHANGING, verify against current Microsoft docs before changing:
#   - "Delegate Azure role assignment management to others with conditions"
#     and the attribute reference "Azure role assignment condition actions and
#     attributes" (attribute names, allowed operators, condition_version 2.0).
#   - Built-in role names. Microsoft renames and adds roles, especially for
#     AI services; a renamed role makes the lookup below fail at plan time,
#     which is the safe way to fail.
#
# What this does NOT limit (known, see PR notes):
#   - Scope. Conditions cannot restrict where the new assignment points, so an
#     allowed role can be assigned at subscription scope, including over the
#     state resource group. That is the same Stage 4 gap as Contributor
#     (identity.tf): move state and pipeline identities out of the workload
#     subscription, or add a deny assignment.
#   - Workload identities the apply identity creates itself. It can create a
#     managed identity and then give it an allowed role. The allow-list is
#     what keeps that harmless: only read-style roles are on it by default.
# -----------------------------------------------------------------------------

# Role GUIDs are looked up by name at plan time, never committed. Built-in role
# GUIDs are the same in every tenant, but the repo's GUID check does not know
# that, and name lookups read better in review.
data "azurerm_role_definition" "rbac_admin" {
  name  = "Role Based Access Control Administrator"
  scope = data.azurerm_subscription.current.id
}

data "azurerm_role_definition" "apply_assignable" {
  for_each = toset(var.apply_assignable_roles)

  name  = each.value
  scope = data.azurerm_subscription.current.id

  lifecycle {
    # Second guard, on what the role can actually DO rather than its name.
    # Refuses any role that could itself grant access or do everything:
    # "*", "Microsoft.Authorization/*", ".../roleAssignments/write" and
    # similar. Catches custom roles and renamed roles the name check misses.
    postcondition {
      condition = alltrue(flatten([
        for p in self.permissions : [
          for a in concat(p.actions, tolist(p.data_actions)) :
          !can(regex("(?i)^(\\*|\\*/write|microsoft\\.authorization/(\\*|\\*/write|roleassignments/(\\*|write)|roledefinitions/(\\*|write)))$", a))
        ]
      ]))
      error_message = "Role \"${each.value}\" can grant access or perform any action. It must not be on apply_assignable_roles."
    }
  }
}

locals {
  # Sorted so the condition text is stable between plans.
  apply_assignable_role_guids = sort([
    for r in data.azurerm_role_definition.apply_assignable : r.role_definition_id
  ])

  # Principals that must never receive a role from the pipeline.
  apply_excluded_principals = sort([
    azurerm_user_assigned_identity.apply.principal_id,
    azurerm_user_assigned_identity.plan.principal_id,
  ])

  # Condition syntax: Azure ABAC, condition_version 2.0. Two clauses joined by
  # AND: one for writes (checks the @Request), one for deletes (checks the
  # existing @Resource). "!(ActionMatches{...}) OR (rules)" reads as "if it is
  # not this action, this clause does not apply; if it is, the rules must
  # hold". Any action not listed is unaffected by the condition.
  #
  # Kept on one line: Azure stores the string as sent, and a single line is
  # what Microsoft's own examples use. Changing it replaces the assignment.
  apply_rbac_rules = {
    for source in ["Request", "Resource"] : source => join(" AND ", [
      "@${source}[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${join(", ", local.apply_assignable_role_guids)}}",
      "@${source}[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}",
      "@${source}[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${join(", ", local.apply_excluded_principals)}}",
    ])
  }

  apply_rbac_condition = join(" AND ", [
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (${local.apply_rbac_rules["Request"]}))",
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (${local.apply_rbac_rules["Resource"]}))",
  ])
}

# Default allow-list (var.apply_assignable_roles) and why each role is on it:
#
#   Reader                        Agents read deployed resources (for the
#                                 network compliance agent: NSGs, routes,
#                                 peerings, firewall policy).
#   Key Vault Secrets User        Workloads read secrets they need (read only;
#                                 never Secrets Officer or Administrator).
#   AcrPull                       Container Apps pull agent images from the
#                                 registry with a managed identity, no admin
#                                 user or registry password.
#   Monitoring Metrics Publisher  Agents send telemetry to Application
#                                 Insights with Entra auth instead of an
#                                 instrumentation key.
#
# Deliberately NOT on the list yet, added in the stage that first needs them:
#   - Foundry / Azure AI model access roles (Stage 2; names change often).
#   - Storage data roles (Stage 2, once the retrieval store is chosen). A blob
#     data role at subscription scope would cover the state container.
#   - A custom read role for Network Watcher effective rules/routes and IP
#     flow verify (when the agent is built). Creating a custom role needs
#     roleDefinitions/write, which this identity does not have: the bootstrap
#     (run by a human Owner) will create it.
#   - Any write role (for example Network Contributor for the vulnerable
#     build). If ever needed, set it in that build's own tfvars, never in
#     this default list.
resource "azurerm_role_assignment" "apply_rbac_admin" {
  scope                            = data.azurerm_subscription.current.id
  role_definition_name             = data.azurerm_role_definition.rbac_admin.name
  principal_id                     = azurerm_user_assigned_identity.apply.principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
  description                      = "Pipeline may assign only allow-listed roles, only to workload service principals, never to pipeline identities. Managed by bootstrap/."

  condition_version = "2.0"
  condition         = local.apply_rbac_condition
}
