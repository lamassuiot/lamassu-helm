#!/usr/bin/env bash
set -euo pipefail

chart=charts/lamassu
namespace=lamassu-test

render() {
  local output=$1
  local release=$2
  shift 2
  helm template "$release" "$chart" --namespace "$namespace" "$@" >"$output"
}

policy_count() {
  grep -c -- '-network-policy$' < <(
    yq -r 'select(.kind == "NetworkPolicy") | .metadata.name' "$1"
  )
}

assert_no_policies() {
  if grep -q '^kind: NetworkPolicy$' "$1"; then
    echo "Expected no chart-managed NetworkPolicies in $1" >&2
    exit 1
  fi
}

default_render=/tmp/lamassu-network-policy-default.yaml
disabled_render=/tmp/lamassu-network-policy-disabled.yaml
wfx_disabled_render=/tmp/lamassu-network-policy-wfx-disabled.yaml
ports_render=/tmp/lamassu-network-policy-ports.yaml
aws_render=/tmp/lamassu-network-policy-aws.yaml
first_release=/tmp/lamassu-network-policy-first.yaml
second_release=/tmp/lamassu-network-policy-second.yaml
envoy_namespace_render=/tmp/lamassu-network-policy-envoy-namespace.yaml

render "$default_render" lamassu
test "$(policy_count "$default_render")" -eq 9

for component in ca kms va ui alerts device-manager dms-manager authz; do
  envoy_selectors=$(yq -r \
    'select(.kind == "NetworkPolicy") |
     select(.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "'"$component"'") |
     .spec.ingress[] |
     select(.from[0].namespaceSelector != null) |
     [
       .from[0].namespaceSelector.matchLabels["kubernetes.io/metadata.name"],
       .from[0].podSelector.matchLabels["gateway.envoyproxy.io/owning-gateway-name"],
       .from[0].podSelector.matchLabels["gateway.envoyproxy.io/owning-gateway-namespace"]
     ] | @tsv' \
    "$default_render")
  grep -Fxq $'envoy-gateway-system\tlamassu-gateway\tlamassu-test' <<<"$envoy_selectors"
done

test "$(yq -r \
  'select(.kind == "NetworkPolicy") |
   select(.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "wfx") |
   .spec.ingress[] |
   select(.from[0].namespaceSelector != null) |
   [
     .from[0].namespaceSelector.matchLabels["kubernetes.io/metadata.name"],
     .from[0].podSelector.matchLabels["gateway.envoyproxy.io/owning-gateway-name"],
     .from[0].podSelector.matchLabels["gateway.envoyproxy.io/owning-gateway-namespace"]
   ] | @tsv' "$default_render" |
  grep -Fxc $'envoy-gateway-system\tlamassu-gateway\tlamassu-test')" -eq 2

render "$envoy_namespace_render" lamassu \
  --set networkPolicy.envoyNamespace=custom-envoy-system
test "$(yq -r \
  'select(.kind == "NetworkPolicy") |
   .spec.ingress[] |
   select(.from[0].namespaceSelector != null) |
   .from[0].namespaceSelector.matchLabels["kubernetes.io/metadata.name"]' \
  "$envoy_namespace_render" | grep -Fxc 'custom-envoy-system')" -eq 10

render "$disabled_render" lamassu --set networkPolicy.enabled=false
assert_no_policies "$disabled_render"

render "$wfx_disabled_render" lamassu --set services.wfx.enabled=false
test "$(policy_count "$wfx_disabled_render")" -eq 8
if yq -r 'select(.kind == "NetworkPolicy") | .metadata.name' "$wfx_disabled_render" |
  grep -q -- 'wfx-network-policy$'; then
  echo "WFX NetworkPolicy rendered while WFX is disabled" >&2
  exit 1
fi

render "$ports_render" lamassu \
  --set services.wfx.clientPort=19080 \
  --set services.wfx.managementPort=19081
wfx_ports=$(yq -o=json -I=0 \
  'select(.kind == "NetworkPolicy") |
   select(.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "wfx") |
   [.spec.ingress[].ports[0].port]' \
  "$ports_render" | grep -Fx '[19080,19081]')
test "$wfx_ports" = '[19080,19081]'

render "$aws_render" lamassu \
  --set services.connectors.aws-production.type=awsiot \
  --set services.connectors.aws-production.image=test
ca_callers=$(yq -r \
  'select(.kind == "NetworkPolicy") |
   select(.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "ca") |
   .spec.ingress[].from[].podSelector.matchLabels["app.kubernetes.io/component"]' \
  "$aws_render")
grep -qx 'aws-connector-aws-production' <<<"$ca_callers"

authz_callers=$(yq -r \
  'select(.kind == "NetworkPolicy") |
   select(.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "authz") |
   .spec.ingress[].from[].podSelector.matchLabels["app.kubernetes.io/component"]' \
  "$default_render")
for caller in ca kms va device-manager dms-manager alerts; do
  grep -qx "$caller" <<<"$authz_callers"
done

render "$first_release" first --set networkPolicy.enabled=true
helm template second "$chart" --namespace "$namespace" --set networkPolicy.enabled=true >"$second_release"
for rendered in "$first_release" "$second_release"; do
  release=$(basename "$rendered" | sed -E 's/.*-(first|second)\.yaml/\1/')
  test "$(yq -r \
    'select(.kind == "NetworkPolicy") |
     .spec.podSelector.matchLabels["app.kubernetes.io/instance"]' "$rendered" |
    grep -c "^${release}$")" -eq 9
done

first_policy=$(yq -r \
  'select(.kind == "NetworkPolicy") |
   select(.spec.podSelector.matchLabels["app.kubernetes.io/component"] == "ca") |
   .spec.ingress[].from[].podSelector.matchLabels["app.kubernetes.io/instance"]' \
  "$first_release")
if grep -qx 'second' <<<"$first_policy"; then
  echo "First release policy permits the second release" >&2
  exit 1
fi

echo "NetworkPolicy render tests passed"
