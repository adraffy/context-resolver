#!/usr/bin/env bash
# Vendor files from ensdomains/ens-std, unmodified except for a provenance line.
#
#   tools/sync-ens-std.sh <ens-std checkout>          copy the files at its HEAD commit
#   tools/sync-ens-std.sh <ens-std checkout> --check  compare the copies with the commit they name
set -euo pipefail

src=${1:?usage: sync-ens-std.sh <ens-std checkout> [--check]}
mode=${2:-}
dst=$(cd "$(dirname "$0")/../src/vendor/ens-std" && pwd)

# what the resolvers need, and what those files import
files=(
    IEnhancedAccessControl.sol
    IPermissionedResolver.sol
    IRegistry.sol
    IRegistryV1.sol
    IResolverProfiles.sol
    IStandards.sol
    LibIntrospection.sol
    LibResolution.sol
    NameCoder.sol
)

head=$(git -C "$src" rev-parse HEAD)
status=0
for file in "${files[@]}"; do
    if [[ $mode == --check ]]; then
        commit=$(sed -nE '1s|.*ens-std ([0-9a-f]{40}) .*|\1|p' "$dst/$file")
        if ! git -C "$src" show "$commit:src/$file" | diff -q - <(tail -n +2 "$dst/$file") >/dev/null; then
            echo "modified: $file ($commit)"
            status=1
        fi
    else
        {
            echo "// Vendored from ensdomains/ens-std $head src/$file (do not edit, see tools/sync-ens-std.sh)"
            git -C "$src" show "$head:src/$file"
        } >"$dst/$file"
        echo "copied: $file"
    fi
done
exit $status
