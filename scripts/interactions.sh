#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Lets only collaborators open pull requests on every repo of the
# nubis-weather org, and limits issues, pull requests and comments on its
# public repos to collaborators and org members for six months. GitHub has no
# lasting setting for who opens issues: the org limit expires, so run the
# script again before it does.
#
# Run it locally with gh logged in as an org owner; the org limit needs a
# token with the admin:org scope.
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

if [[ "${DRY_RUN:-}" == 1 ]]; then
  for repo in "${repos[@]}"; do
    gh api "repos/${owner}/${repo}" --jq '"\(.full_name): pull requests by \(.pull_request_creation_policy)"'
  done
  gh api "orgs/${owner}/interaction-limits" --jq '"\(.origin // "org"): \(.limit // "no limit") until \(.expires_at // "-")"'
  exit 0
fi

for repo in "${repos[@]}"; do
  gh api -X PATCH "repos/${owner}/${repo}" -f pull_request_creation_policy=collaborators_only >/dev/null
  echo "✔ ${owner}/${repo}: pull requests by collaborators only"
done

gh api -X PUT "orgs/${owner}/interaction-limits" -f limit=collaborators_only -f expiry=six_months \
  --jq '"✔ \(.origin) limited to \(.limit) until \(.expires_at)"'
