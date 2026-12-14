#!/usr/bin/env bash
set -euo pipefail

# Read-only, staging-only prototype of the Bits Maintenance lifecycle for one
# Cloud Run service. It writes evidence artifacts locally; it never changes
# Cloud Run, traffic, GitHub, Cloud Build, or Datadog state.

usage() {
  cat >&2 <<'EOF'
usage: scripts/serverless-maintenance-prototype.sh [project] [region] [service] [--output-dir DIR]

The output directory receives enrollment.json, inventory.json, plan.json,
verification.json, and summary.json. Defaults to a temporary directory.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

project="${1:-datadog-serverless-gcp-demo}"
region="${2:-europe-west1}"
service="${3:-datadog-cloud-run-cd-demo-git}"
shift $(( $# >= 3 ? 3 : $# ))
output_dir=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output-dir)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      output_dir="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

command -v gcloud >/dev/null || { echo "gcloud is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

if [[ -z "$output_dir" ]]; then
  output_dir="$(mktemp -d "${TMPDIR:-/tmp}/serverless-maintenance.XXXXXX")"
else
  mkdir -p "$output_dir"
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
canonical_id="//run.googleapis.com/projects/${project}/locations/${region}/services/${service}"
service_json="$(gcloud run services describe "$service" --project="$project" --region="$region" --format=json)"
ready_revision="$(jq -r '.status.latestReadyRevisionName // empty' <<<"$service_json")"
[[ -n "$ready_revision" ]] || { echo "service has no latest ready revision" >&2; exit 1; }
revision_json="$(gcloud run revisions describe "$ready_revision" --project="$project" --region="$region" --format=json)"

traffic_json="$(jq -c '[.status.traffic[]? | {revision: (.revisionName // null), tag: (.tag // null), percent: (.percent // 0), url: (.url // null)}]' <<<"$service_json")"
effective_revision="$(jq -r 'map(select(.revision != null and .percent > 0)) | max_by(.percent) | .revision // empty' <<<"$traffic_json")"
env_json="$(jq -c '(.spec.containers[0].env // []) | map(if .valueFrom then {name, value: "<secret-reference>"} else {name, value} end) | from_entries' <<<"$revision_json")"
labels_json="$(jq -c '.metadata.labels // {}' <<<"$revision_json")"
image="$(jq -r '.spec.containers[0].image // empty' <<<"$revision_json")"
service_url="$(jq -r '.status.url // empty' <<<"$service_json")"
repo_url="$(jq -r '.DD_GIT_REPOSITORY_URL // empty' <<<"$env_json")"
runtime_commit="$(jq -r '.DD_GIT_COMMIT_SHA // .DD_VERSION // empty' <<<"$env_json")"
label_commit="$(jq -r '."commit-sha" // empty' <<<"$labels_json")"
trigger_id="$(jq -r '."gcb-trigger-id" // empty' <<<"$labels_json")"
init_digest="$(sed -n 's/^FROM gcr.io\/datadoghq\/serverless-init@\(sha256:[0-9a-f]*\).*/\1/p' "$repo_root/Dockerfile" | head -n1)"

ready_condition="$(jq -r '[.status.conditions[]? | select(.type == "Ready") | .status] | first // "Unknown"' <<<"$revision_json")"
inventory_enabled="$(jq -r '.DD_SERVERLESS_INIT_INVENTORY_ENABLED // "false"' <<<"$env_json")"
metadata_enabled="$(jq -r '.DD_SERVERLESS_INIT_METADATA_ENABLED // "false"' <<<"$env_json")"
logs_enabled="$(jq -r '.DD_LOGS_ENABLED // "false"' <<<"$env_json")"

cat >"$output_dir/enrollment.json" <<EOF
$(jq -n \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg canonical_id "$canonical_id" --arg project "$project" --arg region "$region" \
  --arg service "$service" --arg service_url "$service_url" --arg repo_url "$repo_url" \
  '{state:"simulated", mode:"read_only", generated_at:$generated_at, enrollment_key:$canonical_id,
    target:{kind:"cloud_run_service", resource_id:$canonical_id, project:$project, region:$region,
      service:$service, service_url:$service_url}, source:{repository_url:$repo_url},
    persistence:{would_write:"serverless enrollment record", table:"atom.enrolled_cloud_resources", committed:false},
    safety:{staging_only:true, mutation:"none"}}')
EOF

cat >"$output_dir/inventory.json" <<EOF
$(jq -n \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg service "$service" \
  --arg revision "$ready_revision" --arg image "$image" --arg init_digest "$init_digest" \
  --arg runtime_commit "$runtime_commit" --arg label_commit "$label_commit" \
  --arg repo_url "$repo_url" --argjson env "$env_json" --argjson labels "$labels_json" \
  '{generated_at:$generated_at, target:{service:$service, revision:$revision},
    runtime:{image:$image, serverless_init_source:"Dockerfile", serverless_init_digest:$init_digest,
      environment:$env, labels:$labels}, source:{repository_url:$repo_url, runtime_commit:$runtime_commit,
      label_commit:$label_commit}, evidence:{inventory_flag:(($env.DD_SERVERLESS_INIT_INVENTORY_ENABLED // "false") == "true"),
      metadata_flag:(($env.DD_SERVERLESS_INIT_METADATA_ENABLED // "false") == "true"),
      dependency_inventory:"container image + pinned serverless-init digest"}}')
EOF

cat >"$output_dir/plan.json" <<EOF
$(jq -n \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg service "$service" \
  --arg revision "$ready_revision" --arg image "$image" --arg repo_url "$repo_url" \
  --arg trigger_id "$trigger_id" --arg branch "nina.rei/SVLS-9465/serverless-maintenance-prototype" \
  '{generated_at:$generated_at, state:"dry_run", mutation:"none", target:{kind:"cloud_run_service", service:$service, revision:$revision},
    observed:{image:$image, repository_url:$repo_url, cloud_build_trigger_id:$trigger_id},
    proposed:{scope:"staging only", mechanism:"repository change -> existing Cloud Build trigger -> immutable Cloud Run revision",
      branch:$branch, pull_request:"not created", merge:"not performed", traffic_change:"none"},
    gates:["enrollment persisted", "source attribution present", "inventory snapshot complete", "expected revision ready",
      "expected commit/image digest verified", "intended traffic verified", "traces and logs verified"],
    next_step:"Generate a reviewable repository patch only after all gates pass"}')
EOF

log_json="$(gcloud logging read \
  "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"${service}\"" \
  --project="$project" --freshness=24h --limit=20 --format=json 2>/dev/null || printf '[]')"

cat >"$output_dir/verification.json" <<EOF
$(jq -n \
  --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg ready_revision "$ready_revision" \
  --arg effective_revision "$effective_revision" --arg runtime_commit "$runtime_commit" \
  --arg label_commit "$label_commit" --arg ready_condition "$ready_condition" \
  --arg inventory_enabled "$inventory_enabled" --arg metadata_enabled "$metadata_enabled" \
  --arg logs_enabled "$logs_enabled" --argjson traffic "$traffic_json" --argjson logs "$log_json" \
  '{generated_at:$generated_at, read_only:true, cloud_run:{ready_revision:$ready_revision, ready_condition:$ready_condition,
      effective_traffic_revision:$effective_revision, traffic:$traffic, ready_revision_is_effective_traffic:($ready_revision == $effective_revision)},
    provenance:{runtime_commit:$runtime_commit, label_commit:$label_commit, runtime_matches_label:($runtime_commit == $label_commit)},
    telemetry:{serverless_init_inventory_enabled:($inventory_enabled == "true"), serverless_init_metadata_enabled:($metadata_enabled == "true"),
      logs_enabled:($logs_enabled == "true"), cloud_logging_records_seen:($logs|length), traces_queried:false,
      datadog_logs_queried:false}, safety:{traffic_mutated:false, revision_mutated:false, repository_mutated:false},
    blockers:[
      (if $ready_condition != "True" then "latest ready revision is not Ready" else empty end),
      (if $ready_revision != $effective_revision then "latest ready revision is not receiving effective traffic" else empty end),
      (if $runtime_commit != $label_commit then "runtime DD_GIT_COMMIT_SHA does not match Cloud Run commit-sha label" else empty end)
    ]}')
EOF

jq -n --slurpfile enrollment "$output_dir/enrollment.json" --slurpfile inventory "$output_dir/inventory.json" \
  --slurpfile plan "$output_dir/plan.json" --slurpfile verification "$output_dir/verification.json" \
  '{prototype:"serverless-maintenance", enrollment:$enrollment[0], inventory:$inventory[0], plan:$plan[0], verification:$verification[0]}' \
  >"$output_dir/summary.json"

printf '%s\n' "$output_dir"
