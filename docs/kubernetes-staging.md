# Kubernetes staging test drive

This guide adds a disposable GKE Autopilot cluster and a pinned Datadog Agent release for a Fleet Kubernetes upgrade test. It is separate from the existing Cloud Run demo. The commands create billable GCP resources; run them only after confirming the active project is an approved sandbox.

## What this tests

- GKE Autopilot cluster discovery in the Datadog staging organization.
- Datadog Agent inventory and the prerequisites for enrolling the cluster in Bits Maintenance.
- Fleet's Kubernetes upgrade preview with an Agent version managed from this repository.

The normal Fleet remote-upgrade schedules target Linux or Windows hosts; Datadog documents that they do not upgrade Agents in containerized workloads. The Kubernetes upgrade card in Fleet is a separate preview that proposes pull requests. Creating the cluster and seeing Agent inventory does not prove that the preview can map this repository or complete an upgrade.

Bits Maintenance and Fleet Agent upgrades are separate flows. Bits Maintenance requires Container Monitoring, an installed Agent, Kubernetes Explorer, organization source-code connections, and explicit cluster enrollment. Fleet's Kubernetes preview should be validated from **Fleet Automation → Upgrades → Agents in Kubernetes** after the cluster and source repository are visible.

## Prerequisites

- A disposable GCP sandbox project with billing enabled, the GKE API enabled, and permission to create/delete GKE clusters.
- `gcloud`, `kubectl`, and Helm installed. Authenticate with the normal company GCP workflow and confirm the project below; this guide does not start an authentication flow.
- A Datadog API key stored in Google Secret Manager and access to the Datadog staging organization at `datad0g.com`.
- The repository's GitHub connection available to the Fleet Kubernetes preview. The existing Cloud Build trigger listens for pushes to `main` and deploys the Cloud Run service. Keep this test on the feature branch; do not merge a Fleet-generated PR to `main` until you intentionally accept that Cloud Run deployment.

## Set the staging target

```shell
export GCP_PROJECT_ID="$(gcloud config get-value project)"
export GKE_LOCATION="europe-west1"
export GKE_CLUSTER_NAME="bits-agent-staging"
export DD_API_KEY_SECRET_NAME="dd-api-key-gcp-staging"

test -n "$GCP_PROJECT_ID"
gcloud config get-value project
```

Check that the printed project is the intended sandbox. If it is not, stop and set `GCP_PROJECT_ID` explicitly. The default Secret Manager name is the staging key already referenced by this repository's Cloud Run guide; change it if your sandbox uses another secret. Do not print or copy the key value.

## Create the cluster

GKE Autopilot creates and manages the underlying nodes. This command creates a regional cluster and can incur charges while it exists.

```shell
gcloud services enable container.googleapis.com \
  --project="$GCP_PROJECT_ID"

gcloud container clusters create-auto "$GKE_CLUSTER_NAME" \
  --location="$GKE_LOCATION" \
  --project="$GCP_PROJECT_ID" \
  --release-channel=regular

gcloud container clusters get-credentials "$GKE_CLUSTER_NAME" \
  --location="$GKE_LOCATION" \
  --project="$GCP_PROJECT_ID"
```

## Install the Datadog Agent

Create the Kubernetes Secret by streaming the Secret Manager value directly into `kubectl`; the key is not written to a local file or shell argument.

```shell
kubectl create namespace datadog --dry-run=client -o yaml | kubectl apply -f -

gcloud secrets versions access latest \
  --secret="$DD_API_KEY_SECRET_NAME" \
  --project="$GCP_PROJECT_ID" \
  | kubectl create secret generic datadog-agent \
      --namespace=datadog \
      --from-file=api-key=/dev/stdin \
      --dry-run=client -o yaml \
  | kubectl apply -f -

helm repo add datadog https://helm.datadoghq.com
helm repo update datadog
helm upgrade --install datadog-agent datadog/datadog \
  --version 3.269.1 \
  --namespace datadog \
  --values kubernetes/datadog-values.yaml
```

The chart version and both Agent image tags are pinned. The values enable the GKE Autopilot provider, API-server-based pod discovery, Kubernetes state collection, Orchestrator Explorer, and Remote Configuration. The resource requests and limits follow Datadog's Autopilot guidance; adjust them only if the sandbox's actual scheduling or memory use requires it.

## Verify before enrolling

```shell
kubectl get nodes
kubectl get pods -n datadog
kubectl get pods -n datadog -l app.kubernetes.io/component=agent
```

Wait for the Agent and Cluster Agent pods to be ready. In the Datadog staging organization, confirm that the cluster and Agent inventory appear in Kubernetes Explorer/Fleet. Then use Bits Maintenance setup to verify organization connections and enroll this cluster. A successful Helm release alone does not prove Datadog ingestion, Fleet source mapping, Bits Maintenance enrollment, or an upgrade.

For the Fleet preview, open **Fleet Automation → Upgrades**, choose **Agents in Kubernetes**, and check whether it recognizes the repository and the pinned `7.85.4` version in `kubernetes/datadog-values.yaml`. Review any generated PR and its target branch before merging. The exact preview-to-merge behavior is still subject to confirmation in this staging environment.

## Remove the test cluster

Uninstall the Helm release and delete the GKE cluster when the experiment is complete. Cluster deletion removes its in-cluster Agent and workload state.

```shell
helm uninstall datadog-agent --namespace datadog
gcloud container clusters delete "$GKE_CLUSTER_NAME" \
  --location="$GKE_LOCATION" \
  --project="$GCP_PROJECT_ID"
```

The Secret Manager secret is not deleted by these commands. Keep it if the Cloud Run staging demo still uses it; otherwise review and remove it separately through your normal secret lifecycle process.

## References

- [Create an Autopilot cluster](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/creating-an-autopilot-cluster)
- [Install the Datadog Agent on Kubernetes](https://docs.datadoghq.com/agent/kubernetes/installation/)
- [GKE Autopilot Agent configuration](https://docs.datadoghq.com/containers/kubernetes/distributions/#autopilot)
- [Bits Maintenance setup](https://docs.datadoghq.com/bits_ai/bits_maintenance/setup/)
- [Fleet Automation Agent upgrades](https://docs.datadoghq.com/agent/fleet_automation/upgrade_agents/)
- [Datadog Helm chart releases](https://github.com/DataDog/helm-charts/releases)
