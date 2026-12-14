#!/usr/bin/bash
# Build the noarch RPM from the committed tree (HEAD): a git archive tarball, then rpmbuild -bb with
# its top directory in dist/rpmbuild. Prints the RPM's path. Uncommitted changes are not built.
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(cat VERSION)"
[[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION is not X.Y.Z: ${version}" >&2; exit 1; }
top="${PWD}/dist/rpmbuild"
rpm="novrin-memory-guard-${version}-1.noarch.rpm"

rm -rf "${top}" "dist/${rpm}"
mkdir -p "${top}/SOURCES"
git archive --format=tar.gz --prefix="novrin-memory-guard-${version}/" \
    -o "${top}/SOURCES/novrin-memory-guard-${version}.tar.gz" HEAD
rpmbuild -bb --define "_topdir ${top}" --define "pkg_version ${version}" packaging/novrin-memory-guard.spec >&2
cp "${top}/RPMS/noarch/${rpm}" "dist/${rpm}"
echo "dist/${rpm}"
