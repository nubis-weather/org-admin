# Nubis Weather org admin

The tooling of the `nubis-weather` org admin: repository rulesets and the
bootstrap of the clusters. It is not part of the weather service and no
cluster syncs from it. Every script works on the `nubis-weather` org only.

## Tools

| Tool | What it does |
|---|---|
| `scripts/bootstrap.sh` | creates the kind clusters and hands them to Flux |
| `scripts/rulesets.sh` | creates or updates the rulesets on `main` and the release tags of every repo |
| `scripts/labels.sh` | creates or updates the cluster and agent labels of every repo |
| `scripts/interactions.sh` | lets only collaborators open issues and pull requests, and turns off the wiki, on every repo |

## bootstrap

Run it on the machine that hosts the kind clusters (macOS or Linux), with
`docker`, `kind`, `kubectl`, `helm`, `flux`, `cosign` and `jq` in the `PATH`:

```sh
./scripts/bootstrap.sh                 # all three clusters
./scripts/bootstrap.sh nubis-dev       # one cluster
API_ADDRESS=192.0.2.10 ./scripts/bootstrap.sh   # listen on a private address of the host
```

| Variable | Meaning | Default |
|---|---|---|
| `API_ADDRESS` | address the API servers, the Flux MCP and the agent live ports listen on | `127.0.0.1` |
| `KUBECONFIG_DIR` | where the kubeconfig `kind-<cluster>.yaml` is written | `$HOME/.kube` |
| `WAIT_TIMEOUT` | how long to wait for each FluxInstance to be Ready | `10m` |

| Cluster | Environment | API server | Flux MCP server | Agent live stream |
|---|---|---|---|---|
| `nubis-dev` | `dev` | `16461` | `http://<address>:16471/mcp` | `http://<address>:16481/live` |
| `nubis-staging` | `staging` | `16462` | `http://<address>:16472/mcp` | `http://<address>:16482/live` |
| `nubis-prod` | `production` | `16463` | `http://<address>:16473/mcp` | `http://<address>:16483/live` |

The Flux MCP server has no authentication and acts as cluster admin: set
`API_ADDRESS` to an address that only trusted machines can reach, never a
public one.

The Flux MCP port maps node port `30090` of the cluster, where
[k8s-fleet](https://github.com/nubis-weather/k8s-fleet) runs the MCP server.
The agent live port maps node port `30082`, where a flux-agent deployed in
`agent-system` serves its live stream; it has no authentication either.

The script first verifies the cosign signature of
`oci://ghcr.io/nubis-weather/k8s-fleet` at the tag of each cluster's
environment, `dev`, `staging` or `production`, against the k8s-fleet workflow
that signs it on `main`: `push-dev.yaml`, `promote-staging.yaml` or
`promote-production.yaml`. It refuses to go on if one cannot be verified, so
`nubis-staging` and `nubis-prod` each need a merged k8s-fleet promotion request
whose workflow has finished. It pulls the verified digests, then for each
cluster:

1. creates the single-node kind cluster, unless it exists;
2. installs the Flux Operator chart as the Helm release `flux-operator` in
   `flux-system`, with the values of `clusters/<cluster>/flux-system/flux-operator-values.yaml`;
3. applies `clusters/<cluster>/flux-system/flux-instance.yaml` and waits for
   the FluxInstance to be Ready;
4. prints the cluster's kubeconfig, addresses and versions.

From then on Flux owns the cluster: the FluxInstance syncs `clusters/<cluster>`
from the fleet artifact, Flux Operator adopts and upgrades its own Helm release,
and the infra components and the tenants follow. Running the script again on
a bootstrapped cluster changes nothing: it finds the kind cluster, and the
Flux Operator release and the FluxInstance managed by Flux, and leaves them
to Flux. It still waits for the FluxInstance to be Ready.

Every package is public: the script runs the registry tools with an empty
Docker and Helm registry config, never the user's credentials.

## rulesets

Run it locally, with `gh` logged in as an org admin and `jq` in the `PATH`:

```sh
./scripts/rulesets.sh                  # every repo of the org
./scripts/rulesets.sh k8s-apps nubis   # some repos
DRY_RUN=1 ./scripts/rulesets.sh        # print the rulesets, change nothing
```

It creates two rulesets on each repo, or updates them when they exist:

- `protect-main`, on the default branch: a change to `main` goes through a
  pull request with one approval, and a new push dismisses earlier approvals;
  the pull request must pass the repo's validate checks; `main` cannot be
  force pushed or deleted.
- `protect-releases`, on the `v*` tags: they cannot be moved or deleted, and
  outside the service repos they cannot be created either. In the service
  repos the `Release` workflow, run by hand on `main`, publishes the version to
  staging and tags it.

The repository admin role bypasses every rule: an org admin can still push to
`main` directly, force push it and reset it, and cut or reset releases.
Members, bots and agents with write access go through pull requests, a
promotion of k8s-apps or k8s-fleet included. They release a service by running
its `Release` workflow, and cannot release k8s-charts.

The checks of each repo are listed in `required_checks` in the script. The
script stops before changing anything when a repo has none listed, so a new
repo, or a renamed validate job, starts with a change there.

## labels

Run it locally, with `gh` logged in as an org admin:

```sh
./scripts/labels.sh                    # every repo of the org
./scripts/labels.sh k8s-apps k8s-fleet # some repos
DRY_RUN=1 ./scripts/labels.sh          # print the labels, change nothing
```

It creates `cluster/nubis-dev`, `cluster/nubis-staging`,
`cluster/nubis-prod` and `agent/flux-bot` on each repo, or updates their
color and description when they exist, renames the labels the script lists
as renamed, and deletes the labels it lists as removed. A Flux agent puts
its cluster's label and its own on every issue and pull request it opens,
which tells the issues of each cluster's agent apart from each other and
from people's; the routine that opened an item is in a hidden marker at the
end of its body. A promotion request, opened by a workflow, has the labels of
the agent that reports on it. A person who adds both labels to an issue hands
it to that agent. Run it again after creating a repo, before the first push to it, or
adding an agent.

## GitHub App

The Flux agents authenticate to GitHub as the App
[`nubis-weather-agent`](https://github.com/apps/nubis-weather-agent), owned
by the org and installed on all its repositories. One App serves every agent;
each agent's tool rules decide what it may do. The workflows of k8s-apps and
k8s-fleet open the promotion requests as the same App.

| Repository permission | Access |
|---|---|
| Contents, Pull requests, Issues | write |
| Actions | write: dispatch, re-run and cancel workflow runs |
| Checks, Deployments, Metadata | read |

It has no webhook, no organization permissions, and no Workflows or
Administration permission: it cannot change a workflow, a setting or a
ruleset. It is not an admin, so its pull requests need an approval and the
validate checks. It cannot create `v*` tags in k8s-apps, k8s-fleet and
k8s-charts; in the service repos it can, so it must leave them to the `Release`
workflow. It can dispatch the promote workflows of k8s-apps and k8s-fleet, which
promote only the digest pinned on `main`.

GitHub has no API to create an org's App: an org admin creates it once in the
browser, from the org's settings or through GitHub's App manifest flow, then
installs it on all repositories. The agents read its private key from a Secret
in Flux's GitHub App format (`githubAppID`, `githubAppInstallationOwner`,
`githubAppPrivateKey`). The workflows read it from the repository secrets
`AGENT_APP_CLIENT_ID` and `AGENT_APP_PRIVATE_KEY` of k8s-apps and k8s-fleet: set
both on a recreated repo before the first push to it.

## interactions

Run it locally, with `gh` logged in as an org admin:

```sh
./scripts/interactions.sh              # every repo of the org
./scripts/interactions.sh k8s-apps     # some repos
DRY_RUN=1 ./scripts/interactions.sh    # print the current settings
```

It sets who can open issues and pull requests on each repo to collaborators
only, and turns off the wiki. Org members with access to a repo are its collaborators.
