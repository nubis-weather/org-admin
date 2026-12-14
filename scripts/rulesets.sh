#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Creates or updates the ruleset protect-main on the default branch of every
# repo in the nubis-weather org: changes go through a pull request with one
# approval and the repo's validate checks, and main can be neither force
# pushed nor deleted. The repository admin role bypasses every rule, so an
# org admin can still push, force push and reset main.
#
# Run it locally with gh logged in as an org admin. Every repo must have its
# checks listed in required_checks: the script stops before changing anything
# when one does not.
#
# Environment:
#   DRY_RUN  1 prints the ruleset of each repo and changes nothing

set -euo pipefail

readonly owner='nubis-weather'
readonly ruleset_name='protect-main'
# The GitHub Actions app, which reports the validate checks.
readonly actions_app_id='15368'
# The built-in repository admin role.
readonly admin_role_id='5'

usage() {
  echo "usage: $(basename "$0") [-h] [repo...]  (default: every repo of ${owner})"
}

die() {
  echo "✗ $*" >&2
  exit 1
}

# required_checks prints, one per line, the checks a pull request to the repo
# must pass: the jobs of its validate workflow.
required_checks() {
  case "$1" in
    k8s-apps | k8s-fleet) printf '%s\n' 'actions / validate' 'manifests / validate' ;;
    k8s-charts) printf '%s\n' 'actions / validate' 'chart / validate' ;;
    nubis | nowcast | forecast | climate | station | satellite | radar | service-template)
      printf '%s\n' 'actions / validate' 'image / validate' ;;
    .github) printf '%s\n' 'lint / validate' ;;
    org-admin) printf '%s\n' 'actions / validate' 'scripts' ;;
    *) return 1 ;;
  esac
}

# ruleset prints the ruleset of the repo as JSON.
ruleset() {
  local checks
  checks="$(required_checks "$1" | jq -R . | jq -s .)"
  jq -n --arg name "${ruleset_name}" --argjson checks "${checks}" \
    --argjson app "${actions_app_id}" --argjson admin "${admin_role_id}" '{
    name: $name,
    target: "branch",
    enforcement: "active",
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
    bypass_actors: [{actor_id: $admin, actor_type: "RepositoryRole", bypass_mode: "always"}],
    rules: [
      {type: "deletion"},
      {type: "non_fast_forward"},
      {type: "pull_request", parameters: {
        required_approving_review_count: 1,
        dismiss_stale_reviews_on_push: true,
        require_code_owner_review: false,
        require_last_push_approval: false,
        required_review_thread_resolution: false}},
      {type: "required_status_checks", parameters: {
        strict_required_status_checks_policy: false,
        required_status_checks: [$checks[] | {context: ., integration_id: $app}]}}
    ]}'
}

# apply creates the ruleset of the repo, or updates it when it exists.
apply() {
  local repo="$1" body id
  body="$(ruleset "${repo}")"
  if [[ "${DRY_RUN:-}" == 1 ]]; then
    echo "# ${repo}"
    echo "${body}"
    return
  fi
  id="$(gh api "repos/${owner}/${repo}/rulesets" \
    --jq ".[] | select(.name == \"${ruleset_name}\") | .id")"
  if [[ -n "${id}" ]]; then
    gh api -X PUT "repos/${owner}/${repo}/rulesets/${id}" --input - <<<"${body}" >/dev/null
    echo "✔ ${repo}: ${ruleset_name} updated"
  else
    gh api -X POST "repos/${owner}/${repo}/rulesets" --input - <<<"${body}" >/dev/null
    echo "✔ ${repo}: ${ruleset_name} created"
  fi
}

main() {
  if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then
    usage
    exit 0
  fi
  command -v gh >/dev/null || die "gh is not installed"
  command -v jq >/dev/null || die "jq is not installed"

  local repos=("$@") repo missing=()
  if [[ ${#repos[@]} -eq 0 ]]; then
    while IFS= read -r repo; do
      repos+=("${repo}")
    done < <(gh repo list "${owner}" --limit 200 --no-archived --json name --jq '.[].name' | sort)
  fi
  [[ ${#repos[@]} -gt 0 ]] || die "no repos found in ${owner}"
  for repo in "${repos[@]}"; do
    required_checks "${repo}" >/dev/null || missing+=("${repo}")
  done
  [[ ${#missing[@]} -eq 0 ]] || die "no required checks listed for: ${missing[*]}"

  for repo in "${repos[@]}"; do
    apply "${repo}"
  done
}

main "$@"
