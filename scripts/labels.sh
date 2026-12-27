#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Creates or updates the cluster and agent labels on every repo in the
# nubis-weather org: cluster/nubis-dev, cluster/nubis-staging and
# cluster/nubis-prod, and agent/<name> for each Flux agent, renames the labels
# listed as renamed and deletes the labels listed as removed. A Flux agent
# puts its cluster's label and its own on every issue and pull request it
# opens, so each cluster's agent's issues are told apart from each other's and
# from people's. A promotion request, opened by a workflow, has the labels of
# the agent that reports on it. The routine that opened an item is in its title
# and in a marker at the end of its body.
#
# Run it locally with gh logged in as an org admin.
#
# Environment:
#   DRY_RUN  1 prints the labels of each repo and changes nothing

set -euo pipefail

readonly owner='nubis-weather'
# One line per label: name, color, description.
readonly labels='cluster/nubis-dev|0e8a16|For or about the nubis-dev cluster
cluster/nubis-staging|fbca04|For or about the nubis-staging cluster
cluster/nubis-prod|d93f0b|For or about the nubis-prod cluster
agent/flux-bot|1d76db|For the flux-bot agent: opened by it, or a person hands it the work'
# Labels renamed on every repo, old name then new: the issues keep the label.
readonly renamed='agent/flux-admin|agent/flux-bot'
# Labels deleted from every repo, with the label taken off its issues.
readonly removed='routine/check-flux
routine/upgrade-flux
routine/report-suspended
routine/scan-cves'

usage() {
  echo "usage: $(basename "$0") [-h] [repo...]  (default: every repo of ${owner})"
}

case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
esac

if [[ $# -gt 0 ]]; then
  repos=("$@")
else
  mapfile -t repos < <(gh repo list "${owner}" --limit 200 --no-archived --json name -q '.[].name' | sort)
fi

for repo in "${repos[@]}"; do
  # A rename comes first: creating the new name would leave two labels.
  while IFS='|' read -r old new; do
    if [[ "${DRY_RUN:-}" == 1 ]]; then
      echo "${owner}/${repo}: rename ${old} to ${new}"
      continue
    fi
    existing="$(gh label list -R "${owner}/${repo}" --limit 200 --json name -q '.[].name')"
    if grep -qxF "${old}" <<<"${existing}" && ! grep -qxF "${new}" <<<"${existing}"; then
      gh label edit "${old}" -R "${owner}/${repo}" --name "${new}" >/dev/null
    fi
  done <<<"${renamed}"
  while IFS='|' read -r name color description; do
    if [[ "${DRY_RUN:-}" == 1 ]]; then
      echo "${owner}/${repo}: ${name} #${color} ${description}"
      continue
    fi
    gh label create "${name}" -R "${owner}/${repo}" --color "${color}" \
      --description "${description}" --force >/dev/null
  done <<<"${labels}"
  while read -r name; do
    if [[ "${DRY_RUN:-}" == 1 ]]; then
      echo "${owner}/${repo}: delete ${name}"
      continue
    fi
    if grep -qxF "${name}" <<<"$(gh label list -R "${owner}/${repo}" --limit 200 --json name -q '.[].name')"; then
      gh label delete "${name}" -R "${owner}/${repo}" --yes >/dev/null
    fi
  done <<<"${removed}"
  [[ "${DRY_RUN:-}" == 1 ]] || echo "✔ ${owner}/${repo}"
done
