#!/usr/bin/env bash
# Install the matched HDFS Gen 3 fixture dependency for HBase E2E.
set -euo pipefail

readonly helm="$1" kubectl="$2"
readonly commit=3e75c015a32811dc21ff360de588ae8655c4f16c
readonly digest=sha256:ffae8d5cbe646e9a904b90d2b15c4fc8bab282c2783ced147d5eaf4c97607208
readonly version=0.0.0-dev
readonly tag="$version@$digest" ns=kubedoop-operators release=hdfs-operator
readonly image="quay.io/zncdatadev/hdfs-operator:$tag"

# Rebuild the chart from the same source as the image because the historical
# OCI chart is no longer available and the floating dev chart can change schema.
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
git -C "$src" init -q
git -C "$src" fetch --depth=1 https://github.com/zncdatadev/hdfs-operator.git "$commit"
git -C "$src" checkout --detach FETCH_HEAD
test "$(git -C "$src" rev-parse HEAD)" = "$commit"

"$helm" package "$src/deploy/helm/$release" --version "$version" --app-version "$version" --destination "$src"
chart="$src/$release-$version.tgz"
rendered=$("$helm" template "$release" "$chart" --namespace "$ns" --set-string "image.tag=$tag")
grep -Fq "image: \"$image\"" <<<"$rendered"
if "$helm" upgrade --install --create-namespace --namespace "$ns" --wait "$release" "$chart" --set-string "image.tag=$tag"; then
  :
else
  status=$?
  "$kubectl" -n "$ns" get deployments,pods -l "app.kubernetes.io/instance=$release" -o wide >&2 || true
  "$kubectl" -n "$ns" get pods -l "app.kubernetes.io/instance=$release" -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\t"}{.status.containerStatuses[*].imageID}{"\t"}{.status.containerStatuses[*].state}{"\n"}{end}' >&2 || true
  while IFS= read -r pod; do
    [[ -n "$pod" ]] || continue
    "$kubectl" -n "$ns" events --for "$pod" --types=Warning >&2 || true
  done < <("$kubectl" -n "$ns" get pods -l "app.kubernetes.io/instance=$release" -o name)
  exit "$status"
fi

deployed=$("$kubectl" -n "$ns" get deployments -l "app.kubernetes.io/instance=$release" \
  -o jsonpath='{.items[*].spec.template.spec.containers[*].image}')
test "$deployed" = "$image"
running=$("$kubectl" -n "$ns" get pods -l "app.kubernetes.io/instance=$release" -o jsonpath='{.items[*].status.containerStatuses[*].imageID}')
test -n "$running"
printf 'HDFS fixture requested image: %s; running imageID: %s\n' "$image" "$running"
"$kubectl" wait --for=condition=Established --timeout=60s crd/hdfsclusters.hdfs.kubedoop.dev
for fixture in test/e2e/setup/hdfs.yaml test/e2e/kerberos/hdfs.yaml; do
  awk '/^---[[:space:]]*$/ { selected=0 } /^apiVersion: hdfs\.kubedoop\.dev\// { selected=1 } selected' "$fixture" \
    | "$kubectl" -n default create --dry-run=server --validate=strict -f -
done
