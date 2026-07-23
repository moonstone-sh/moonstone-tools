#!/usr/bin/env bash
set -euo pipefail

# Usage: ./publish-to-moonstone-sh.sh [<name> <version> [token]]
# With no name/version, publishes every runtime version found in artifacts/.
# Or set MOONSTONE_PUBLISH_TOKEN or MOONSTONE_TOKEN in the environment.

NAME=${1:-}
VERSION=${2:-}
TOKEN=${3:-${MOONSTONE_PUBLISH_TOKEN:-${MOONSTONE_TOKEN:-}}}

if [[ $# -eq 1 ]]; then
    echo "Usage: $0 [<name> <version> [token]]"
    exit 2
fi

if [[ -z "$TOKEN" ]]; then
    echo "Error: MOONSTONE_PUBLISH_TOKEN or MOONSTONE_TOKEN is not set."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ARTIFACTS_DIR="${RUNTIME_ARTIFACTS_DIR:-$SCRIPT_DIR/artifacts}"
ARTIFACTS_DIR="$(cd "$ARTIFACTS_DIR" && pwd)"
REGISTRY_URL="${MOONSTONE_PUBLISH_URL:-https://registry.moonstone.sh/api/registry/v0/publish}"
BALLAD_WORKSPACE="${MOONSTONE_BALLAD_WORKSPACE:-$TOOLS_ROOT}"

# First-party runtime releases must include every supported Unix target. A source
# blob is attached to each runtime artifact, but it never counts as a target.
UNIX_RUNTIME_TARGETS=(
    "aarch64-macos"
    "x86_64-macos"
    "x86_64-linux-gnu"
    "x86_64-linux-musl"
    "aarch64-linux-gnu"
    "aarch64-linux-musl"
    "x86_64-freebsd"
    "aarch64-freebsd"
)

required_targets_for_runtime() {
    case "$1" in
        luajit)
            printf '%s\n' "${UNIX_RUNTIME_TARGETS[@]}"
            ;;
        *)
            printf '%s\n' "${UNIX_RUNTIME_TARGETS[@]}" "riscv64-linux-gnu"
            ;;
    esac
}

validate_runtime_matrix() {
    local name=$1
    local version=$2
    local missing=()
    local target

    while IFS= read -r target; do
        [[ -n "$target" ]] || continue
        if [[ ! -s "$ARTIFACTS_DIR/$name-$version-$target.tar.zst" ]]; then
            missing+=("$target")
        fi
    done < <(required_targets_for_runtime "$name")

    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "Refusing to publish incomplete $name $version runtime matrix." >&2
        echo "Missing target artifacts:" >&2
        printf '  %s\n' "${missing[@]}" >&2
        echo "Build every required target before publishing; source archives do not satisfy this check." >&2
        return 1
    fi
}

if [[ ! -d "$BALLAD_WORKSPACE/.moonstone/env" ]]; then
    sibling_ballad="$TOOLS_ROOT/../../../../ballad"
    if [[ -d "$sibling_ballad/.moonstone/env" ]]; then
        BALLAD_WORKSPACE="$sibling_ballad"
    else
        echo "Error: no active Moonstone environment. Run moon sync in this workspace or set MOONSTONE_BALLAD_WORKSPACE to a synced Ballad checkout." >&2
        exit 1
    fi
fi

publish_runtime() {
    local name=$1
    local version=$2

    local artifacts=()
    for f in "$ARTIFACTS_DIR/$name-$version-"*.tar.zst; do
        if [[ -f "$f" ]]; then
            artifacts+=("$f")
        fi
    done

    if [[ ${#artifacts[@]} -eq 0 ]]; then
        echo "No artifacts found for $name $version in $ARTIFACTS_DIR"
        return 1
    fi

    validate_runtime_matrix "$name" "$version"

    echo "Found ${#artifacts[@]} artifacts for $name $version"
    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        printf 'Would publish %s %s:\n' "$name" "$version"
        printf '  %s\n' "${artifacts[@]}"
        return 0
    fi

    echo "Generating runtime descriptor with Ballad..."
    (
        cd "$BALLAD_WORKSPACE"
        export RUNTIME_NAME="$name"
        export RUNTIME_PACKAGE_NAME="moonstone/$name"
        export RUNTIME_VERSION="$version"
        export RUNTIME_ARTIFACTS_DIR="$ARTIFACTS_DIR"
        export RUNTIME_REGISTRY_OUT="$ARTIFACTS_DIR"
        export RUNTIME_PUBLISH=1
        export MOONSTONE_PUBLISH_TOKEN="$TOKEN"
        export MOONSTONE_PUBLISH_URL="$REGISTRY_URL"

        if [[ "$BALLAD_WORKSPACE" == "$TOOLS_ROOT" ]]; then
            moon exec ballad play "$TOOLS_ROOT/scripts/runtime/runtime-registry.partiture.lua"
        else
            moon exec lua src/main.lua play "$TOOLS_ROOT/scripts/runtime/runtime-registry.partiture.lua"
        fi
    )

    echo ""
    echo "Successfully published $name $version to Moonstone registry via Ballad."
}

if [[ -n "$NAME" ]]; then
    publish_runtime "$NAME" "$VERSION"
    exit $?
fi

TARGETS=("${UNIX_RUNTIME_TARGETS[@]}" "riscv64-linux-gnu")

RUNTIME_GROUPS=()
RUNTIME_GROUP_KEYS=$'\n'
for artifact in "$ARTIFACTS_DIR"/*.tar.zst; do
    [[ -f "$artifact" ]] || continue
    base=$(basename "$artifact" .tar.zst)
    for target in "${TARGETS[@]}"; do
        suffix="-$target"
        if [[ "$base" == *"$suffix" ]]; then
            name_version=${base%"$suffix"}
            name=${name_version%%-*}
            version=${name_version#"$name-"}
            group="$name $version"
            if [[ "$RUNTIME_GROUP_KEYS" != *$'\n'"$group"$'\n'* ]]; then
                RUNTIME_GROUP_KEYS+="$group"$'\n'
                RUNTIME_GROUPS+=("$group")
            fi
            break
        fi
    done
done

if [[ ${#RUNTIME_GROUPS[@]} -eq 0 ]]; then
    echo "No runtime artifacts found in $ARTIFACTS_DIR"
    exit 1
fi

echo "Publishing ${#RUNTIME_GROUPS[@]} runtime version group(s) from $ARTIFACTS_DIR:"
for group in "${RUNTIME_GROUPS[@]}"; do
    echo "  $group"
done

for group in "${RUNTIME_GROUPS[@]}"; do
    read -r name version <<< "$group"
    publish_runtime "$name" "$version"
done
