#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROLE="$ROOT/mac/Sources/superconnect-app/Services/Connection/Role"
PRIMARY="$ROOT/mac/Sources/SuperconnectPrivateMirrorPrimary"
MAX_LINES=500

required=(
  HostConnection.swift
  HostConnectionDiagnostics.swift
  HostConnectionRecoveryRuntime.swift
  HostSessionRuntime.swift
  HostSourcePipeline.swift
  HostMediaRouter.swift
  HostMediaRouter+Routing.swift
  HostMediaLedgerDriver.swift
  HostReliableVideoGate.swift
  HostTelemetryRuntime.swift
)

for name in "${required[@]}"; do
  file="$ROLE/$name"
  [[ -f "$file" ]] || {
    print -u2 -- "mac_host_atomic_module_missing: $name"
    exit 1
  }
  lines="$(wc -l < "$file" | tr -d '[:space:]')"
  (( lines <= MAX_LINES )) || {
    print -u2 -- "mac_host_atomic_module_oversized: $name lines=$lines limit=$MAX_LINES"
    exit 1
  }
done

controller="$PRIMARY/PrimaryDisplayController.swift"
owner="$PRIMARY/PrimaryDisplayTopologyOwner.swift"
[[ -f "$controller" && -f "$owner" ]] || {
  print -u2 -- 'mac_primary_display_topology_owner_missing'
  exit 1
}
grep -Fq 'CGDisplayCreateUUIDFromDisplayID' "$controller" || {
  print -u2 -- 'mac_primary_display_stable_identity_missing'
  exit 1
}
grep -Fq '.forAppOnly' "$controller" || {
  print -u2 -- 'mac_primary_display_app_lifetime_scope_missing'
  exit 1
}
if grep -Fq '.forSession' "$controller"; then
  print -u2 -- 'mac_primary_display_session_lifetime_scope_forbidden'
  exit 1
fi
grep -Fq 'public final class PrimaryDisplayTopologyOwner' "$owner" || {
  print -u2 -- 'mac_primary_display_process_owner_missing'
  exit 1
}

grep -Fq 'let sessionRuntime: HostSessionRuntime' "$ROLE/HostConnection.swift" || {
  print -u2 -- 'mac_host_session_runtime_not_owned'
  exit 1
}
grep -Fq 'let sourcePipeline: HostSourcePipeline' "$ROLE/HostConnection.swift" || {
  print -u2 -- 'mac_host_source_pipeline_not_owned'
  exit 1
}
grep -Fq 'let telemetryRuntime: HostTelemetryRuntime' "$ROLE/HostConnection.swift" || {
  print -u2 -- 'mac_host_telemetry_runtime_not_owned'
  exit 1
}
grep -Fq 'private let mediaRouter: HostMediaRouter' "$ROLE/HostSourcePipeline.swift" || {
  print -u2 -- 'mac_host_media_router_not_owned_by_pipeline'
  exit 1
}
grep -Fq 'let mediaLedger = HostMediaLedgerDriver()' "$ROLE/HostMediaRouter.swift" || {
  print -u2 -- 'mac_host_media_ledger_not_owned_by_router'
  exit 1
}

if grep -Fq $'mac/Sources/superconnect-app/Services/Connection/Role/HostConnection.swift\t' \
    "$ROOT/qa/baselines/module-size-debt.tsv"; then
  print -u2 -- 'mac_host_module_size_debt_not_retired'
  exit 1
fi

print -- 'ok: Mac HostConnection ownership-closed atomic modules'
