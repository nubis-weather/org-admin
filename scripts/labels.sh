#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Creates or updates the cluster and routine labels on every repo in the
# nubis-weather org: cluster/nubis-dev, cluster/nubis-staging and
# cluster/nubis-prod, and routine/<routine> for each routine of the cluster
# admin agents. A Flux agent puts its cluster's label and its routine's label
# on every issue and pull request it opens, so the issues of each cluster's
# agent are told apart from each other and from people's, and one routine's
# from another's.
#
# Run it locally with gh logged in as an org admin.
#
# Environment:
#   DRY_RUN  1 prints the labels of each repo and changes nothing

set -euo pipefail

readonly owner='nubis-weather'
# One line per label: name, color, description.
readonly labels='cluster/nubis-dev|0e8a16|Opened by or about the nubis-dev cluster
cluster/nubis-staging|fbca04|Opened by or about the nubis-staging cluster
cluster/nubis-prod|d93f0b|Opened by or about the nubis-prod cluster
routine/check-flux|1d76db|Opened by the check-flux routine of a Flux agent
routine/upgrade-flux|1d76db|Opened by the upgrade-flux routine of a Flux agent
routine/report-suspended|1d76db|Opened by the report-suspended routine of a Flux agent
routine/scan-cves|1d76db|Opened by the scan-cves routine of a Flux agent'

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
  while IFS='|' read -r name color description; do
    if [[ "${DRY_RUN:-}" == 1 ]]; then
      echo "${owner}/${repo}: ${name} #${color} ${description}"
      continue
    fi
    gh label create "${name}" -R "${owner}/${repo}" --color "${color}" \
      --description "${description}" --force >/dev/null
  done <<<"${labels}"
  [[ "${DRY_RUN:-}" == 1 ]] || echo "✔ ${owner}/${repo}"
done
