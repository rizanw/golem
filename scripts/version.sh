#!/bin/bash
# Print Golem's version string.
#
#   version.sh tag <ref>   prints X.Y.Z when <ref> is exactly vX.Y.Z, else exits 1
#   version.sh dev         the newest v[0-9]* tag reachable from HEAD of the git repository
#                          in the current directory, without the v, plus -dev;
#                          0.0.0-dev when there is no such tag or no repository
set -euo pipefail

usage() { echo "usage: version.sh tag <ref> | version.sh dev" >&2; exit 2; }

case "${1:-}" in
    tag)
        [[ $# -eq 2 ]] || usage
        number='(0|[1-9][0-9]*)'
        if [[ "$2" =~ ^v$number\.$number\.$number$ ]]; then
            printf '%s\n' "${2#v}"
        else
            echo "not a release tag: $2" >&2
            exit 1
        fi
        ;;
    dev)
        [[ $# -eq 1 ]] || usage
        if latest="$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null)"; then
            printf '%s-dev\n' "${latest#v}"
        else
            echo "0.0.0-dev"
        fi
        ;;
    *)
        usage
        ;;
esac
