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

assert_ingress_rules() {
  local rendered=$1
  shift
  local actual expected
  actual=$(yq -N -r '
    select(.kind == "NetworkPolicy") |
    .spec as $spec |
    $spec.ingress[] |
    (.from // [null])[] as $peer |
    (.ports // [null])[] |
    [
      $spec.podSelector.matchLabels["app.kubernetes.io/component"],
      ($peer.podSelector.matchLabels["app.kubernetes.io/component"] //
        $peer.podSelector.matchLabels["gateway.envoyproxy.io/owning-gateway-name"]),
      .protocol,
      .port
    ] | join(" ")' "$rendered" | sed '/^$/d' | LC_ALL=C sort)
  expected=$(
    {
      cat <<'RULES'
alerts lamassu-gateway TCP 8085
authz alerts TCP 8085
authz ca TCP 8085
authz device-manager TCP 8085
authz dms-manager TCP 8085
authz kms TCP 8085
authz lamassu-gateway TCP 8085
authz va TCP 8085
ca device-manager TCP 8085
ca dms-manager TCP 8085
ca lamassu-gateway TCP 8085
ca test TCP 8085
ca va TCP 8085
device-manager dms-manager TCP 8085
device-manager lamassu-gateway TCP 8085
device-manager test TCP 8085
dms-manager lamassu-gateway TCP 8085
dms-manager test TCP 8085
kms ca TCP 8085
kms lamassu-gateway TCP 8085
kms va TCP 8085
ui lamassu-gateway TCP 8085
ui test TCP 8085
va lamassu-gateway TCP 8085
va test TCP 8085
wfx lamassu-gateway TCP 9080
wfx lamassu-gateway TCP 9081
RULES
      if (( $# )); then
        printf '%s\n' "$@"
      fi
    } | LC_ALL=C sort
  )
  if ! diff -u --label 'expected ingress rules' --label "$rendered" \
    <(printf '%s\n' "$expected") <(printf '%s\n' "$actual"); then
    echo "Unexpected ingress rules in $rendered (destination, caller, protocol, port)" >&2
    return 1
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
assert_ingress_rules "$default_render"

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
  --set-string networkPolicy.envoyNamespace=123
if ! test "$(yq -r \
  'select(.kind == "NetworkPolicy") |
   .spec.ingress[] |
   select(.from[0].namespaceSelector != null) |
   .from[0].namespaceSelector.matchLabels["kubernetes.io/metadata.name"] |
   select(tag == "!!str")' \
  "$envoy_namespace_render" | grep -Fxc '123')" -eq 10; then
  echo 'Expected every Envoy peer to select namespace "123" as a string' >&2
  exit 1
fi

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
assert_ingress_rules "$aws_render" \
  'ca aws-connector-aws-production TCP 8085' \
  'device-manager aws-connector-aws-production TCP 8085' \
  'dms-manager aws-connector-aws-production TCP 8085'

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
