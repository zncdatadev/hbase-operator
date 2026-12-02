#!/usr/bin/env bash
# Install the matched HDFS Gen 3 fixture dependency for HBase E2E.
set -euo pipefail

readonly helm="$1" kubectl="$2"
readonly commit=c791ea958668ea0e71074f43316073ad098319a5
readonly digest=sha256:ba1a7b2a5564e56b1fabbd959a3a3faf37241c79ed6138b99cda2ce694941f32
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
"$helm" upgrade --install --create-namespace --namespace "$ns" --wait "$release" "$chart" --set-string "image.tag=$tag"

deployed=$("$kubectl" -n "$ns" get deployments -l "app.kubernetes.io/instance=$release" \
  -o jsonpath='{.items[*].spec.template.spec.containers[*].image}')
test "$deployed" = "$image"
"$kubectl" wait --for=condition=Established --timeout=60s crd/hdfsclusters.hdfs.kubedoop.dev
for fixture in test/e2e/setup/hdfs.yaml test/e2e/kerberos/hdfs.yaml; do
  awk '/^---[[:space:]]*$/ { selected=0 } /^apiVersion: hdfs\.kubedoop\.dev\// { selected=1 } selected' "$fixture" \
    | "$kubectl" -n default create --dry-run=server --validate=strict -f -
done
