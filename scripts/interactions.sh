#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Lets only collaborators open issues and pull requests on every repo of the
# nubis-weather org, and turns off its wiki.
#
# Run it locally with gh logged in as an org admin.
#
# Environment:
#   DRY_RUN  1 prints the current settings and changes nothing

set -euo pipefail

readonly owner='nubis-weather'

case "${1:-}" in
  -h | --help)
    echo "usage: $(basename "$0") [-h] [repo...]  (default: every repo of ${owner})"
    exit 0
    ;;
esac

if [[ $# -gt 0 ]]; then
  repos=("$@")
else
  mapfile -t repos < <(gh repo list "${owner}" --limit 200 --no-archived --json name -q '.[].name' | sort)
fi

for repo in "${repos[@]}"; do
  if [[ "${DRY_RUN:-}" == 1 ]]; then
    # shellcheck disable=SC2016 # GraphQL variables, not shell
    gh api graphql -f owner="${owner}" -f name="${repo}" -f query='
      query($owner: String!, $name: String!) {
        repository(owner: $owner, name: $name) { nameWithOwner issueCreationPolicy pullRequestCreationPolicy hasWikiEnabled }
      }' --jq '.data.repository | "\(.nameWithOwner): issues by \(.issueCreationPolicy), pull requests by \(.pullRequestCreationPolicy), wiki \(.hasWikiEnabled)"'
    continue
  fi
  id="$(gh api "repos/${owner}/${repo}" --jq .node_id)"
  # shellcheck disable=SC2016 # GraphQL variables, not shell
  gh api graphql -f id="${id}" -f query='
    mutation($id: ID!) {
      updateRepository(input: {repositoryId: $id, issueCreationPolicy: COLLABORATORS_ONLY, pullRequestCreationPolicy: COLLABORATORS_ONLY, hasWikiEnabled: false}) {
        repository { nameWithOwner }
      }
    }' --jq '"✔ \(.data.updateRepository.repository.nameWithOwner): issues and pull requests by collaborators only, no wiki"'
done
