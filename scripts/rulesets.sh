#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Creates or updates two rulesets on every repo in the nubis-weather org:
# protect-main on the default branch, where changes go through a pull request
# with one approval and the repo's validate checks, and main can be neither
# force pushed nor deleted; and protect-releases on the v* tags, which no one
# but an admin can create, move or delete. The repository admin role bypasses
# every rule, so an org admin can still push, force push and reset main, and
# cut or reset releases. In the service repos protect-releases leaves tag
# creation open: their Release workflow, run by hand, tags the version it
# publishes, and a tag there releases nothing by itself.
#
# Run it locally with gh logged in as an org admin. Every repo must have its
# checks listed in required_checks: the script stops before changing anything
# when one does not.
#
# Environment:
#   DRY_RUN  1 prints the ruleset of each repo and changes nothing

set -euo pipefail

readonly owner='nubis-weather'
readonly branch_ruleset='protect-main'
readonly tag_ruleset='protect-releases'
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
    k8s-apps | k8s-fleet)
      printf '%s\n' 'lint / validate' 'promotion / validate' ;;
    k8s-charts) printf '%s\n' 'actions / validate' 'chart / validate' ;;
    k8s-policies) printf '%s\n' 'actions / validate' 'documents' ;;
    nubis | nowcast | forecast | climate | station | satellite | radar | service-template)
      printf '%s\n' 'actions / validate' 'image / validate' ;;
    .github) printf '%s\n' 'lint / validate' ;;
    org-admin) printf '%s\n' 'actions / validate' 'scripts' ;;
    *) return 1 ;;
  esac
}

# branch_rules prints the protect-main ruleset of the repo as JSON.
branch_rules() {
  local checks
  checks="$(required_checks "$1" | jq -R . | jq -s .)"
  jq -n --arg name "${branch_ruleset}" --argjson checks "${checks}" \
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

# release_by_workflow succeeds for the repos whose Release workflow creates
# the v* tag: the services and their template.
release_by_workflow() {
  case "$1" in
    nubis | nowcast | forecast | climate | station | satellite | radar | service-template) return 0 ;;
    *) return 1 ;;
  esac
}

# tag_rules prints the protect-releases ruleset of the repo as JSON.
tag_rules() {
  local create=true
  if release_by_workflow "$1"; then
    create=false
  fi
  jq -n --arg name "${tag_ruleset}" --argjson admin "${admin_role_id}" \
    --argjson create "${create}" '{
    name: $name,
    target: "tag",
    enforcement: "active",
    conditions: {ref_name: {include: ["refs/tags/v*"], exclude: []}},
    bypass_actors: [{actor_id: $admin, actor_type: "RepositoryRole", bypass_mode: "always"}],
    rules: ((if $create then [{type: "creation"}] else [] end)
      + [{type: "update"}, {type: "deletion"}])}'
}

# apply creates the named ruleset of the repo from the JSON body, or updates
# it when it exists.
apply() {
  local repo="$1" name="$2" body="$3" id
  if [[ "${DRY_RUN:-}" == 1 ]]; then
    echo "# ${repo}: ${name}"
    echo "${body}"
    return
  fi
  id="$(gh api "repos/${owner}/${repo}/rulesets" \
    --jq ".[] | select(.name == \"${name}\") | .id")"
  if [[ -n "${id}" ]]; then
    gh api -X PUT "repos/${owner}/${repo}/rulesets/${id}" --input - <<<"${body}" >/dev/null
    echo "✔ ${repo}: ${name} updated"
  else
    gh api -X POST "repos/${owner}/${repo}/rulesets" --input - <<<"${body}" >/dev/null
    echo "✔ ${repo}: ${name} created"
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
    apply "${repo}" "${branch_ruleset}" "$(branch_rules "${repo}")"
    apply "${repo}" "${tag_ruleset}" "$(tag_rules "${repo}")"
  done
}

main "$@"
