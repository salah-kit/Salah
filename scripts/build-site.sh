#!/usr/bin/env bash
# Builds Salah's website: the home page and the support page from site/, and the privacy
# policy from docs/privacy.md, so the policy is written once. The Site workflow publishes it
# to https://salah-kit.github.io/Salah/ from main; scripts/check-site.py checks what this
# builds.
#
# Usage: scripts/build-site.sh [output-directory]
#   output-directory  where the site goes, relative to the current directory (default:
#                     .build/site in the repository). It must be new, empty, or an earlier
#                     output of this script, which the build replaces.
#
# Needs pandoc: brew install pandoc, or apt-get install pandoc.

set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
readonly repo_root
# A relative output folder is relative to where the script runs from, as check-site.py's
# argument is.
if [[ $# -ge 1 ]]; then
  if [[ "$1" == /* ]]; then
    site_dir="$1"
  else
    site_dir="${PWD}/$1"
  fi
else
  site_dir="${repo_root}/.build/site"
fi
# Without its final slashes, so a link to a folder is seen as a link rather than its target.
while [[ "${site_dir}" == */ && "${site_dir}" != / ]]; do
  site_dir="${site_dir%/}"
done
readonly site_dir
# Every build leaves this empty file in its output. Only a folder that has it, or an empty
# one, is replaced, so a mistyped output folder, such as site or docs, is never deleted. The
# Pages artifact leaves out hidden files, so the marker isn't published.
readonly marker=".build-site-output"

if [[ -e "${site_dir}" || -L "${site_dir}" ]]; then
  if [[ -L "${site_dir}" || ! -d "${site_dir}" ]]; then
    echo "error: ${site_dir} isn't a folder; choose a new or empty folder" >&2
    exit 1
  fi
  if [[ -n "$(ls -A -- "${site_dir}")" && ! -f "${site_dir}/${marker}" ]]; then
    echo "error: ${site_dir} has files that build-site.sh didn't make; choose a new or empty folder" >&2
    exit 1
  fi
fi

if ! command -v pandoc >/dev/null; then
  echo "error: build-site.sh needs pandoc (brew install pandoc)" >&2
  exit 1
fi

cd "${repo_root}"

# Start from an empty folder, so a page taken out of the sources can't linger in the site.
if [[ -e "${site_dir}" ]]; then
  rm -r -- "${site_dir}"
fi
mkdir -p "${site_dir}/support" "${site_dir}/privacy"
: >"${site_dir}/${marker}"

# page SOURCE OUTPUT ROOT TITLE [CURRENT]
#   ROOT     the path from the page back to the site's root, which its links start with
#   CURRENT  the header link that names this page: support or privacy
page() {
  local args=(--from gfm --to html5 --standalone --template site/template.html
    --metadata "pagetitle=$4" --variable "root=$3")
  if [[ $# -ge 5 ]]; then
    args+=(--variable "$5=true")
  fi
  pandoc "${args[@]}" --output "$2" "$1"
}

page site/index.md "${site_dir}/index.html" "" "Salah"
page site/support.md "${site_dir}/support/index.html" "../" "Support · Salah" support
page docs/privacy.md "${site_dir}/privacy/index.html" "../" "Privacy Policy · Salah" privacy
cp site/site.css "${site_dir}/site.css"
cp Design/Previews/app-icon.png "${site_dir}/app-icon.png"

echo "Built the site in ${site_dir}"
