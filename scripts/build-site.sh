#!/usr/bin/env bash
# Builds Salah's website: the home page and the support page from site/, and the privacy
# policy from docs/privacy.md, so the policy is written once. The Site workflow publishes it
# to https://salah-kit.github.io/Salah/ from main; scripts/check-site.py checks what this
# builds.
#
# Usage: scripts/build-site.sh [output-directory]
#   output-directory  where the site goes (default: .build/site)
#
# Needs pandoc: brew install pandoc, or apt-get install pandoc.

set -euo pipefail

cd "$(dirname "$0")/.."

readonly site_dir="${1:-.build/site}"

if ! command -v pandoc >/dev/null; then
  echo "error: build-site.sh needs pandoc (brew install pandoc)" >&2
  exit 1
fi

# Start from an empty folder, so a page taken out of the sources can't linger in the site.
if [[ -e "${site_dir}" ]]; then
  rm -r -- "${site_dir}"
fi
mkdir -p "${site_dir}/support" "${site_dir}/privacy"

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
