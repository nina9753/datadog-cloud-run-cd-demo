#!/usr/bin/env bash
set -euo pipefail

# Read-only Cloud Run evidence collector for the serverless maintenance prototype.
#
# This intentionally does not call Datadog APIs, change Cloud Run traffic, or
# create a pull request. It produces the evidence a future Bits Maintenance
# enrollment/plan adapter would need before it can safely mutate a repository.

project="${1:-datadog-serverless-gcp-demo}"
region="${2:-europe-west1}"
service="${3:-datadog-cloud-run-cd-demo-git}"

command -v gcloud >/dev/null || { echo "gcloud is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

service_json="$(gcloud run services describe "$service" \
  --project="$project" --region="$region" --format=json)"

canonical_id="//run.googleapis.com/projects/${project}/locations/${region}/services/${service}"
ready_revision="$(jq -r '.status.latestReadyRevisionName // empty' <<<"$service_json")"
service_url="$(jq -r '.status.url // empty' <<<"$service_json")"

traffic_json="$(jq -c '[.status.traffic[]? | {revision: (.revisionName // null), tag: (.tag // null), percent: (.percent // 0), url: (.url // null)}]' <<<"$service_json")"
effective_revision="$(jq -r 'map(select(.revision != null and .percent > 0)) | max_by(.percent) | .revision // empty' <<<"$traffic_json")"

revision_json="$(gcloud run revisions describe "$ready_revision" \
  --project="$project" --region="$region" --format=json)"

env_json="$(jq -c '(.spec.containers[0].env // []) | map(if .valueFrom then {name, value: "<secret-reference>"} else {name, value} end) | from_entries' <<<"$revision_json")"
labels_json="$(jq -c '.metadata.labels // {}' <<<"$revision_json")"

repo_url="$(jq -r '.DD_GIT_REPOSITORY_URL // .DD_GIT_REPOSITORY // empty' <<<"$env_json")"
commit_sha="$(jq -r '.DD_GIT_COMMIT_SHA // .DD_VERSION // empty' <<<"$env_json")"
inventory_flag="$(jq -r '.DD_SERVERLESS_INIT_INVENTORY_ENABLED // "false"' <<<"$env_json")"
trigger_id="$(jq -r '."gcb-trigger-id" // empty' <<<"$labels_json")"
build_id="$(jq -r '."gcb-build-id" // empty' <<<"$labels_json")"

jq -n \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg project "$project" \
  --arg region "$region" \
  --arg service "$service" \
  --arg canonical_id "$canonical_id" \
  --arg service_url "$service_url" \
  --arg ready_revision "$ready_revision" \
  --arg effective_revision "$effective_revision" \
  --arg repo_url "$repo_url" \
  --arg commit_sha "$commit_sha" \
  --arg inventory_flag "$inventory_flag" \
  --arg trigger_id "$trigger_id" \
  --arg build_id "$build_id" \
  --argjson traffic "$traffic_json" \
  --argjson env "$env_json" \
  --argjson labels "$labels_json" \
  '{
    prototype: "serverless-maintenance-dry-run",
    generated_at: $generated_at,
    target: {
      kind: "cloud_run_service",
      resource_id: $canonical_id,
      project: $project,
      region: $region,
      service: $service,
      service_url: $service_url
    },
    deployment: {
      latest_ready_revision: $ready_revision,
      effective_traffic_revision: $effective_revision,
      traffic: $traffic,
      cloud_build_trigger_id: $trigger_id,
      cloud_build_id: $build_id,
      labels: $labels,
      environment: $env
    },
    source: {
      repository_url: $repo_url,
      commit_sha: $commit_sha,
      source_attribution_present: (($repo_url | length) > 0 and ($commit_sha | length) > 0)
    },
    inventory: {
      serverless_init_inventory_enabled: ($inventory_flag == "true"),
      evidence_table: "udm.all.serverless_init_agent",
      evidence_reader: "Atom Retriever via POST /api/unstable/atom/serverless/init-evidence",
      queried_by_this_harness: false
    },
    checks: {
      canonical_resource_identity: true,
      source_attribution: (($repo_url | length) > 0 and ($commit_sha | length) > 0),
      inventory_collection_flag: ($inventory_flag == "true"),
      build_provenance: (($trigger_id | length) > 0 and ($build_id | length) > 0),
      ready_revision_is_effective_traffic: ($ready_revision == $effective_revision)
    },
    plan: {
      state: "dry_run",
      target_kind: "cloud_resource",
      mutation: "none",
      next_step: "Persist serverless enrollment and create an admitted Cloud Run plan before PR generation"
    }
  }'
