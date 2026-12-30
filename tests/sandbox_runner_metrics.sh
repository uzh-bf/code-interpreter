#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
command -v helm >/dev/null

# Like block_root_package_delivery.sh, render only this chart's templates so
# tests do not download Redis or MinIO dependencies or contact a cluster.
mkdir "$TMP_DIR/chart"
cp "$ROOT/helm/codeapi/values.yaml" "$TMP_DIR/chart/values.yaml"
cp -R "$ROOT/helm/codeapi/templates" "$TMP_DIR/chart/templates"
awk '/^dependencies:/{exit} {print}' "$ROOT/helm/codeapi/Chart.yaml" > "$TMP_DIR/chart/Chart.yaml"

render() {
    helm template telemetry "$TMP_DIR/chart" \
        --set executionManifest.privateKey=test \
        --set executionManifest.publicKey=test "$@"
}

resource() {
    local file="$1" kind="$2" name="$3"
    awk -v kind="$kind" -v name="$name" '
        function emit() { if (foundKind && foundName) printf "%s", document }
        /^---$/ { emit(); document=""; foundKind=0; foundName=0; next }
        { document=document $0 "\n" }
        $0 == "kind: " kind { foundKind=1 }
        $0 == "  name: " name { foundName=1 }
        END { emit() }
    ' "$file"
}

contains() {
    if ! grep -Fq -- "$2" "$1"; then
        echo "Missing '$2' in $(basename "$1")" >&2
        exit 1
    fi
}

check_monitor() {
    local rendered="$1" component="$2" port="$3"
    local monitor="$TMP_DIR/$component-monitor.yaml"
    resource "$rendered" PodMonitor "telemetry-codeapi-$component" > "$monitor"
    contains "$monitor" '    - path: /metrics'
    contains "$monitor" "      port: $port"
    contains "$monitor" '      interval: 17s'
    contains "$monitor" '      scrapeTimeout: 7s'
    # Exact selectors must match the corresponding Deployment's pod labels,
    # including this release, and not accidentally select the service worker.
    sed -n '/^  selector:/,$p' "$monitor" > "$TMP_DIR/selector.yaml"
    contains "$TMP_DIR/selector.yaml" '      app.kubernetes.io/name: codeapi'
    contains "$TMP_DIR/selector.yaml" '      app.kubernetes.io/instance: telemetry'
    contains "$TMP_DIR/selector.yaml" "      app.kubernetes.io/component: $component"
    resource "$rendered" Deployment "telemetry-codeapi-$component" > "$TMP_DIR/deployment.yaml"
    contains "$TMP_DIR/deployment.yaml" "        app.kubernetes.io/component: $component"
    contains "$TMP_DIR/deployment.yaml" "            - name: $port"
}

render > "$TMP_DIR/default.yaml"
if grep -q '^kind: PodMonitor$' "$TMP_DIR/default.yaml"; then
    echo 'metrics.enabled=false must not create PodMonitors' >&2
    exit 1
fi

render --set metrics.enabled=true --set metrics.interval=17s --set metrics.scrapeTimeout=7s \
    --set workerSandbox.sandbox.port=2345 > "$TMP_DIR/enabled.yaml"
check_monitor "$TMP_DIR/enabled.yaml" sandbox-runner sandbox
check_monitor "$TMP_DIR/enabled.yaml" service-worker health
contains "$TMP_DIR/deployment.yaml" '        app.kubernetes.io/instance: telemetry'
resource "$TMP_DIR/enabled.yaml" Deployment telemetry-codeapi-sandbox-runner > "$TMP_DIR/runner.yaml"
contains "$TMP_DIR/runner.yaml" '              containerPort: 2345'

render --namespace control-test --set metrics.enabled=true \
    --set metrics.podMonitorLabels.release=prometheus-test \
    --set metrics.apiAuthorization.credentials.name=api-scrape \
    --set metrics.apiAuthorization.credentials.key=token \
    --set workerSandbox.sandboxRunner.namespaceOverride=sandbox-test > "$TMP_DIR/namespaces.yaml"
resource "$TMP_DIR/namespaces.yaml" PodMonitor telemetry-codeapi-sandbox-runner > "$TMP_DIR/cross-namespace-monitor.yaml"
contains "$TMP_DIR/cross-namespace-monitor.yaml" '  namespaceSelector:'
contains "$TMP_DIR/cross-namespace-monitor.yaml" '    matchNames:'
contains "$TMP_DIR/cross-namespace-monitor.yaml" '      - "sandbox-test"'
resource "$TMP_DIR/namespaces.yaml" Deployment telemetry-codeapi-sandbox-runner > "$TMP_DIR/cross-namespace-runner.yaml"
contains "$TMP_DIR/cross-namespace-runner.yaml" '  namespace: sandbox-test'
for component in api service-worker sandbox-runner egress-gateway file-server tool-call-server; do
    resource "$TMP_DIR/namespaces.yaml" PodMonitor "telemetry-codeapi-$component" > "$TMP_DIR/discovery-monitor.yaml"
    contains "$TMP_DIR/discovery-monitor.yaml" '    release: prometheus-test'
    if [[ "$component" == api ]]; then
        contains "$TMP_DIR/discovery-monitor.yaml" '      authorization:'
        contains "$TMP_DIR/discovery-monitor.yaml" '          name: api-scrape'
        contains "$TMP_DIR/discovery-monitor.yaml" '          key: token'
    elif grep -q 'authorization:' "$TMP_DIR/discovery-monitor.yaml"; then
        echo "Unexpected API credentials on $component" >&2
        exit 1
    fi
    resource "$TMP_DIR/namespaces.yaml" Deployment "telemetry-codeapi-$component" > "$TMP_DIR/discovery-deployment.yaml"
    if grep -Fq 'release: prometheus-test' "$TMP_DIR/discovery-deployment.yaml"; then
        echo 'Prometheus discovery labels must not change workload labels' >&2
        exit 1
    fi
done
render --set global.automountServiceAccountToken=true > "$TMP_DIR/opt-in.yaml"
render --set global.automountServiceAccountToken=true --set automountServiceAccountToken=false > "$TMP_DIR/disabled.yaml"
for component in api egress-gateway tool-call-server file-server service-worker sandbox-runner; do
    expected=false
    if [[ "$component" == file-server || "$component" == service-worker ]]; then expected=true; fi
    resource "$TMP_DIR/default.yaml" Deployment "telemetry-codeapi-$component" > "$TMP_DIR/token.yaml"
    contains "$TMP_DIR/token.yaml" "      automountServiceAccountToken: $expected"
    if [[ "$component" != sandbox-runner ]]; then expected=true; fi
    resource "$TMP_DIR/opt-in.yaml" Deployment "telemetry-codeapi-$component" > "$TMP_DIR/token.yaml"
    contains "$TMP_DIR/token.yaml" "      automountServiceAccountToken: $expected"
    resource "$TMP_DIR/disabled.yaml" Deployment "telemetry-codeapi-$component" > "$TMP_DIR/token.yaml"
    contains "$TMP_DIR/token.yaml" '      automountServiceAccountToken: false'
done
resource "$TMP_DIR/enabled.yaml" PodMonitor telemetry-codeapi-sandbox-runner > "$TMP_DIR/same-namespace-monitor.yaml"
if grep -q 'namespaceSelector:' "$TMP_DIR/same-namespace-monitor.yaml"; then
    echo 'default runner discovery must remain in the release namespace' >&2
    exit 1
fi

# Enabling metrics must not silently weaken sandbox isolation.
resource "$TMP_DIR/default.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/default-policy.yaml"
resource "$TMP_DIR/enabled.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/enabled-policy.yaml"
# Use the same configured runner port when comparing policies.
sed 's/port: 2345/port: 2000/' "$TMP_DIR/enabled-policy.yaml" > "$TMP_DIR/normalized-policy.yaml"
cmp "$TMP_DIR/default-policy.yaml" "$TMP_DIR/normalized-policy.yaml"

cat > "$TMP_DIR/scraper.yaml" <<'YAML'
metrics:
  sandboxRunner:
    ingressFrom:
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: metrics-test
        podSelector:
          matchLabels:
            app.kubernetes.io/name: prometheus-test
YAML
render --set metrics.enabled=true --set workerSandbox.sandbox.port=2345 \
    -f "$TMP_DIR/scraper.yaml" > "$TMP_DIR/scraper-render.yaml"
resource "$TMP_DIR/scraper-render.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/scraper-policy.yaml"
contains "$TMP_DIR/scraper-policy.yaml" 'kubernetes.io/metadata.name: metrics-test'
contains "$TMP_DIR/scraper-policy.yaml" 'app.kubernetes.io/name: prometheus-test'
contains "$TMP_DIR/scraper-policy.yaml" 'app.kubernetes.io/component: service-worker'
# The namespace and pod selectors must be ANDed in ONE peer, not two ORed peers.
contains "$TMP_DIR/scraper-policy.yaml" '      - namespaceSelector:'
contains "$TMP_DIR/scraper-policy.yaml" '        podSelector:'
[[ "$(grep -Fc '          port: 2345' "$TMP_DIR/scraper-policy.yaml")" == 2 ]]
# Scraping changes only ingress, never the sandbox egress boundary.
sed -n '/^  egress:/,$p' "$TMP_DIR/scraper-policy.yaml" > "$TMP_DIR/scraper-egress.yaml"
sed -n '/^  egress:/,$p' "$TMP_DIR/default-policy.yaml" > "$TMP_DIR/default-egress.yaml"
cmp "$TMP_DIR/default-egress.yaml" "$TMP_DIR/scraper-egress.yaml"

cat > "$TMP_DIR/service-scraper.yaml" <<'YAML'
metrics:
  serviceEndpoints:
    ingressFrom:
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: metrics-test
        podSelector:
          matchLabels:
            app.kubernetes.io/name: prometheus-test
YAML
render --set metrics.enabled=true -f "$TMP_DIR/service-scraper.yaml" > "$TMP_DIR/service-scraper-render.yaml"
render -f "$TMP_DIR/service-scraper.yaml" > "$TMP_DIR/disabled-service-scraper.yaml"
for component in egress-gateway file-server tool-call-server; do
    resource "$TMP_DIR/default.yaml" NetworkPolicy "telemetry-codeapi-$component" > "$TMP_DIR/service-default.yaml"
    resource "$TMP_DIR/service-scraper-render.yaml" NetworkPolicy "telemetry-codeapi-$component" > "$TMP_DIR/service-scraper-policy.yaml"
    contains "$TMP_DIR/service-scraper-policy.yaml" '      - namespaceSelector:'
    contains "$TMP_DIR/service-scraper-policy.yaml" '        podSelector:'
    contains "$TMP_DIR/service-scraper-policy.yaml" 'kubernetes.io/metadata.name: metrics-test'
    contains "$TMP_DIR/service-scraper-policy.yaml" 'app.kubernetes.io/name: prometheus-test'
    sed -n '/^  egress:/,$p' "$TMP_DIR/service-default.yaml" > "$TMP_DIR/service-default-egress.yaml"
    sed -n '/^  egress:/,$p' "$TMP_DIR/service-scraper-policy.yaml" > "$TMP_DIR/service-scraper-egress.yaml"
    cmp "$TMP_DIR/service-default-egress.yaml" "$TMP_DIR/service-scraper-egress.yaml"
    resource "$TMP_DIR/disabled-service-scraper.yaml" NetworkPolicy "telemetry-codeapi-$component" > "$TMP_DIR/service-disabled.yaml"
    cmp "$TMP_DIR/service-default.yaml" "$TMP_DIR/service-disabled.yaml"
done
resource "$TMP_DIR/service-scraper-render.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/service-only-runner.yaml"
cmp "$TMP_DIR/default-policy.yaml" "$TMP_DIR/service-only-runner.yaml"

render -f "$TMP_DIR/scraper.yaml" > "$TMP_DIR/disabled-scraper.yaml"
resource "$TMP_DIR/disabled-scraper.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/disabled-scraper-policy.yaml"
cmp "$TMP_DIR/default-policy.yaml" "$TMP_DIR/disabled-scraper-policy.yaml"

render --set metrics.enabled=true --set workerSandbox.enabled=false \
    -f "$TMP_DIR/scraper.yaml" > "$TMP_DIR/no-workers.yaml"
[[ -z "$(resource "$TMP_DIR/no-workers.yaml" PodMonitor telemetry-codeapi-sandbox-runner)" ]]
[[ -z "$(resource "$TMP_DIR/no-workers.yaml" PodMonitor telemetry-codeapi-service-worker)" ]]
resource "$TMP_DIR/no-workers.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/no-workers-policy.yaml"
if grep -q prometheus-test "$TMP_DIR/no-workers-policy.yaml"; then
    echo 'disabled workerSandbox must not enable scrape ingress' >&2
    exit 1
fi

# Older values may omit the new subtree; this must remain worker-only ingress.
render --set metrics.enabled=true --set metrics.sandboxRunner=null > "$TMP_DIR/old-values.yaml"
resource "$TMP_DIR/old-values.yaml" NetworkPolicy telemetry-codeapi-sandbox-runner > "$TMP_DIR/old-values-policy.yaml"
cmp "$TMP_DIR/default-policy.yaml" "$TMP_DIR/old-values-policy.yaml"

render --set metrics.enabled=true --set api.enabled=false > "$TMP_DIR/no-api.yaml"
[[ -n "$(resource "$TMP_DIR/no-api.yaml" PodMonitor telemetry-codeapi-sandbox-runner)" ]]
[[ -z "$(resource "$TMP_DIR/no-api.yaml" PodMonitor telemetry-codeapi-api)" ]]

render --set metrics.enabled=true --set metrics.interval= --set metrics.scrapeTimeout= > "$TMP_DIR/no-timing.yaml"
resource "$TMP_DIR/no-timing.yaml" PodMonitor telemetry-codeapi-sandbox-runner > "$TMP_DIR/no-timing-monitor.yaml"
if grep -Eq 'interval:|scrapeTimeout:' "$TMP_DIR/no-timing-monitor.yaml"; then
    echo 'empty scrape timing overrides must defer to Prometheus defaults' >&2
    exit 1
fi

render --set metrics.enabled=true --set networkPolicy.enabled=false \
    -f "$TMP_DIR/scraper.yaml" > "$TMP_DIR/no-policy.yaml"
[[ -n "$(resource "$TMP_DIR/no-policy.yaml" PodMonitor telemetry-codeapi-sandbox-runner)" ]]
if grep -q '^kind: NetworkPolicy$' "$TMP_DIR/no-policy.yaml"; then
    echo 'networkPolicy.enabled=false must not create NetworkPolicies' >&2
    exit 1
fi

# Lifecycle selection is minted by the gateway and observed by the guest.
cat > "$TMP_DIR/lifecycle.yaml" <<'YAML'
egressGateway:
  extraEnv:
    - name: SANDBOX_E2E_LIFECYCLE_CASE
      value: synthetic-render-only
workerSandbox:
  sandboxExtraEnv:
    - name: SANDBOX_E2E_LIFECYCLE_CASE
      value: synthetic-render-only
YAML
if grep -q SANDBOX_E2E_LIFECYCLE_CASE "$TMP_DIR/default.yaml"; then
    echo 'lifecycle observation must remain disabled by default' >&2
    exit 1
fi
render -f "$TMP_DIR/lifecycle.yaml" > "$TMP_DIR/lifecycle-render.yaml"
for component in egress-gateway sandbox-runner; do
    resource "$TMP_DIR/lifecycle-render.yaml" Deployment "telemetry-codeapi-$component" > "$TMP_DIR/lifecycle-$component.yaml"
    contains "$TMP_DIR/lifecycle-$component.yaml" 'name: SANDBOX_E2E_LIFECYCLE_CASE'
    contains "$TMP_DIR/lifecycle-$component.yaml" 'value: synthetic-render-only'
done
[[ "$(grep -c 'name: SANDBOX_E2E_LIFECYCLE_CASE' "$TMP_DIR/lifecycle-render.yaml")" == 2 ]]
render -f "$TMP_DIR/lifecycle.yaml" --set egressGateway.extraEnv=null > "$TMP_DIR/no-gateway-env.yaml"
resource "$TMP_DIR/no-gateway-env.yaml" Deployment telemetry-codeapi-egress-gateway > "$TMP_DIR/no-gateway-env-deployment.yaml"
resource "$TMP_DIR/default.yaml" Deployment telemetry-codeapi-egress-gateway > "$TMP_DIR/default-gateway.yaml"
cmp "$TMP_DIR/default-gateway.yaml" "$TMP_DIR/no-gateway-env-deployment.yaml"

helm lint "$TMP_DIR/chart" --set executionManifest.privateKey=test --set executionManifest.publicKey=test \
    --set metrics.enabled=true -f "$TMP_DIR/scraper.yaml"
echo 'Sandbox runner metrics chart regressions passed'
