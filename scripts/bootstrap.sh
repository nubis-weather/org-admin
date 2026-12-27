#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0

# Bootstraps the Nubis Weather kind clusters: creates each cluster, installs
# Flux Operator and applies the cluster's FluxInstance from the signed
# k8s-fleet artifact at the cluster's environment tag. From then on Flux
# syncs the cluster from k8s-fleet.
#
# Environment:
#   API_ADDRESS     address the API servers, the MCP and the agent live ports listen on (default 127.0.0.1)
#   KUBECONFIG_DIR  directory of the kubeconfig files (default $HOME/.kube)
#   WAIT_TIMEOUT    how long to wait for each FluxInstance to be Ready (default 10m)

set -euo pipefail

readonly owner='nubis-weather'
readonly kind_node_image='kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5'
readonly all_clusters='nubis-dev nubis-staging nubis-prod'
readonly fleet_repo="ghcr.io/${owner}/k8s-fleet"
readonly fleet_issuer='https://token.actions.githubusercontent.com'
readonly fleet_workflows="^https://github\.com/${owner}/k8s-fleet/\.github/workflows"
readonly operator_chart='oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator'
readonly operator_identity='^https://github\.com/controlplaneio-fluxcd/charts/\.github/workflows/release\.yml@refs/tags/v\d+\.\d+\.\d+$'
readonly mcp_node_port='30090'
readonly live_node_port='30082'

api_address="${API_ADDRESS:-127.0.0.1}"
kubeconfig_dir="${KUBECONFIG_DIR:-$HOME/.kube}"
wait_timeout="${WAIT_TIMEOUT:-10m}"

usage() {
  echo "usage: $(basename "$0") [-h] [cluster...]  (clusters: ${all_clusters}; default all)"
}

die() {
  echo "✗ $*" >&2
  exit 1
}

# cluster_index prints N of a cluster: its API server listens on 1646N, its
# MCP node port is mapped to 1647N and the agent live node port to 1648N.
cluster_index() {
  case "$1" in
    nubis-dev) echo 1 ;;
    nubis-staging) echo 2 ;;
    nubis-prod) echo 3 ;;
    *) return 1 ;;
  esac
}

# tag_identity prints the certificate identity, a regular expression, of
# the workflow that signs the fleet artifact for a tag. The cluster that
# follows the tag accepts no other.
tag_identity() {
  case "$1" in
    dev) echo "${fleet_workflows}/push-dev\.yaml@refs/heads/main\$" ;;
    staging) echo "${fleet_workflows}/promote-staging\.yaml@refs/heads/main\$" ;;
    production) echo "${fleet_workflows}/promote-production\.yaml@refs/heads/main\$" ;;
    *) return 1 ;;
  esac
}

# cluster_tag prints the environment tag of the fleet artifact that a
# cluster follows.
cluster_tag() {
  case "$1" in
    nubis-dev) echo dev ;;
    nubis-staging) echo staging ;;
    nubis-prod) echo production ;;
    *) return 1 ;;
  esac
}

# Arguments are checked before any tool runs.
if [[ $# -gt 0 && ( "$1" == '-h' || "$1" == '--help' ) ]]; then
  usage
  exit 0
fi
clusters="$*"
if [[ -z "${clusters}" ]]; then
  clusters="${all_clusters}"
fi
for cluster in ${clusters}; do
  if [[ "${cluster}" == -* ]]; then
    usage >&2
    die "unknown option ${cluster}"
  fi
  cluster_index "${cluster}" >/dev/null || die "unknown cluster ${cluster}, expected one of: ${all_clusters}"
done
[[ -n "${api_address}" ]] || die "API_ADDRESS is empty"

for tool in docker kind kubectl helm flux cosign jq; do
  command -v "${tool}" >/dev/null || die "${tool} not found in PATH"
done

# kind talks to Docker through the Docker CLI. The daemon endpoint of the
# current Docker context is kept in DOCKER_HOST before DOCKER_CONFIG is
# replaced below, since the context lives in the user's Docker config.
if [[ -z "${DOCKER_HOST:-}" ]]; then
  DOCKER_HOST="$(docker context inspect --format '{{.Endpoints.docker.Host}}')"
  export DOCKER_HOST
fi

# Every package is public: the registry tools get an empty config and never
# see the user's Docker or Helm registry credentials.
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT
echo '{}' > "${tmp_dir}/config.json"
export DOCKER_CONFIG="${tmp_dir}"
export HELM_REGISTRY_CONFIG="${tmp_dir}/config.json"

# fetch_fleet verifies the signature of the fleet artifact at a tag and
# pulls the verified digest into the fleet directory of that tag. A digest
# carries the signatures of several workflows: one signature by the tag's
# workflow is enough. It stops the script if there is none, or if the registry
# cannot be read.
fleet_dir=''
fleet_digest=''
fetch_fleet() {
  local fleet_tag="$1" verified digests
  fleet_dir="${tmp_dir}/fleet-${fleet_tag}"
  [[ ! -d "${fleet_dir}" ]] || return 0
  echo "► verifying ${fleet_repo}:${fleet_tag}"
  if ! verified="$(cosign verify "${fleet_repo}:${fleet_tag}" \
    --certificate-oidc-issuer "${fleet_issuer}" \
    --certificate-identity-regexp "$(tag_identity "${fleet_tag}")" 2>"${tmp_dir}/cosign.log")"; then
    cat "${tmp_dir}/cosign.log" >&2
    die "cannot verify the signature of ${fleet_repo}:${fleet_tag}, refusing to bootstrap"
  fi
  digests="$(jq -r '.[].critical.image."docker-manifest-digest"' <<<"${verified}" | sort -u)"
  if [[ ! "${digests}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    die "expected one verified digest of ${fleet_repo}:${fleet_tag}, got: ${digests:-none}"
  fi
  fleet_digest="${digests}"

  echo "► pulling ${fleet_repo}@${fleet_digest}"
  mkdir -p "${fleet_dir}"
  flux pull artifact "oci://${fleet_repo}@${fleet_digest}" --output "${fleet_dir}"
  echo "${fleet_digest}" > "${fleet_dir}.digest"
}

# use_fleet selects the fetched fleet directory and digest of a tag.
use_fleet() {
  fleet_dir="${tmp_dir}/fleet-$1"
  fleet_digest="$(<"${fleet_dir}.digest")"
}

# verify_operator_chart finds the latest Flux Operator chart and verifies its
# signature, the same check the fleet applies once Flux manages the release.
operator_version=''
verify_operator_chart() {
  operator_version="$(helm show chart "${operator_chart}" | awk '/^version:/ {print $2}')"
  [[ -n "${operator_version}" ]] || die "cannot find the latest version of ${operator_chart}"
  echo "► verifying ${operator_chart#oci://}:${operator_version}"
  if ! cosign verify "${operator_chart#oci://}:${operator_version}" \
    --certificate-oidc-issuer "${fleet_issuer}" \
    --certificate-identity-regexp "${operator_identity}" >/dev/null 2>"${tmp_dir}/cosign-operator.log"; then
    cat "${tmp_dir}/cosign-operator.log" >&2
    die "signature verification of the Flux Operator chart ${operator_version} failed"
  fi
}

# create_cluster creates the kind cluster unless it exists. An existing
# cluster is left as is; its kubeconfig is exported again, so the file
# always points at that kind cluster.
create_cluster() {
  local cluster="$1" n="$2" kubeconfig="$3" existing
  existing="$(kind get clusters)"
  if grep -qx "${cluster}" <<<"${existing}"; then
    echo "✔ cluster ${cluster} exists"
    kind export kubeconfig --name "${cluster}" --kubeconfig "${kubeconfig}"
    return
  fi

  echo "► creating cluster ${cluster}"
  kind create cluster --name "${cluster}" --image "${kind_node_image}" \
    --kubeconfig "${kubeconfig}" --wait 5m --config=- <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
networking:
  apiServerAddress: "${api_address}"
  apiServerPort: 1646${n}
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: ${mcp_node_port}
        hostPort: 1647${n}
        listenAddress: "${api_address}"
        protocol: TCP
      - containerPort: ${live_node_port}
        hostPort: 1648${n}
        listenAddress: "${api_address}"
        protocol: TCP
EOF
}

# install_flux installs Flux Operator and applies the FluxInstance of the
# cluster, then waits for the instance to be Ready. The release name and
# namespace must stay flux-operator and flux-system: the fleet's
# flux-operator ResourceSet adopts this release.
install_flux() {
  local cluster="$1" kubeconfig="$2"
  local context="kind-${cluster}"
  local cluster_dir="${fleet_dir}/clusters/${cluster}/flux-system"
  local values="${cluster_dir}/flux-operator-values.yaml"
  local instance="${cluster_dir}/flux-instance.yaml"

  [[ -f "${values}" ]] || die "${values#"${fleet_dir}/"} not found in the fleet artifact"
  [[ -f "${instance}" ]] || die "${instance#"${fleet_dir}/"} not found in the fleet artifact"

  # Once the fleet is applied, a HelmRelease of Flux manages the operator's
  # release, and a Helm upgrade from here would conflict with it.
  if kubectl --kubeconfig "${kubeconfig}" --context "${context}" \
    -n flux-system get helmreleases.helm.toolkit.fluxcd.io flux-operator >/dev/null 2>&1; then
    echo "✔ Flux Operator on ${cluster} is managed by Flux"
  else
    echo "► installing Flux Operator on ${cluster}"
    helm upgrade --install flux-operator "${operator_chart}" --version "${operator_version}" \
      --kubeconfig "${kubeconfig}" --kube-context "${context}" \
      --namespace flux-system --create-namespace \
      --values "${values}" --wait
  fi

  # Once the fleet is applied, Flux manages the FluxInstance from the fleet,
  # and an apply from here would contend with it for the fields.
  if [[ -n "$(kubectl --kubeconfig "${kubeconfig}" --context "${context}" get -f "${instance}" \
    --ignore-not-found -o jsonpath='{.metadata.labels.kustomize\.toolkit\.fluxcd\.io/name}')" ]]; then
    echo "✔ FluxInstance on ${cluster} is managed by Flux"
  else
    echo "► applying the FluxInstance of ${cluster}"
    kubectl --kubeconfig "${kubeconfig}" --context "${context}" apply --server-side -f "${instance}"
  fi
  if ! kubectl --kubeconfig "${kubeconfig}" --context "${context}" wait -f "${instance}" \
    --for=condition=Ready --timeout="${wait_timeout}"; then
    kubectl --kubeconfig "${kubeconfig}" --context "${context}" get -f "${instance}" -o json |
      jq -r '.status.conditions[]? | "  \(.type)=\(.status) \(.reason): \(.message)"' >&2 || true
    die "FluxInstance on ${cluster} is not Ready after ${wait_timeout}"
  fi
}

# print_summary prints where the cluster listens and what runs on it.
print_summary() {
  local cluster="$1" n="$2" kubeconfig="$3"
  local context="kind-${cluster}" chart revision
  chart="$(helm list --kubeconfig "${kubeconfig}" --kube-context "${context}" \
    --namespace flux-system --filter '^flux-operator$' -o json | jq -r '.[0].chart // "unknown"')"
  revision="$(kubectl --kubeconfig "${kubeconfig}" --context "${context}" \
    -n flux-system get fluxinstance -o jsonpath='{.items[0].status.lastAppliedRevision}')"
  cat <<EOF
✔ ${cluster}
  kubeconfig:     ${kubeconfig}
  API server:     https://${api_address}:1646${n}
  Flux MCP:       http://${api_address}:1647${n}/mcp
  Flux Operator:  ${chart}
  Flux:           ${revision:-unknown}
  fleet:          ${fleet_repo}@${fleet_digest}
EOF
}

# Every tag is verified before any cluster is created.
for cluster in ${clusters}; do
  fetch_fleet "$(cluster_tag "${cluster}")"
done
verify_operator_chart

mkdir -p "${kubeconfig_dir}"
for cluster in ${clusters}; do
  n="$(cluster_index "${cluster}")"
  kubeconfig="${kubeconfig_dir}/kind-${cluster}.yaml"
  use_fleet "$(cluster_tag "${cluster}")"
  create_cluster "${cluster}" "${n}" "${kubeconfig}"
  install_flux "${cluster}" "${kubeconfig}"
  print_summary "${cluster}" "${n}" "${kubeconfig}"
done
