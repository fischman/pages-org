#!/usr/bin/env bash
# Publish the current git repo at https://<org>.github.io (its own origin)
# while the source stays under your user account.
#
#   cd my-app && pages-org.sh [org-name]  # Defaults the org name to the directory's name.
#
# Needs: git, ssh-keygen, gh (logged in). Safe to re-run.
set -euo pipefail

unset gh # Use GitHub CLI, not any shell function or alias.

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

for c in git gh ssh-keygen; do command -v "$c" >/dev/null || die "$c not found"; done
gh auth status >/dev/null 2>&1 || die "run: gh auth login"
root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not a git repo"
cd "$root"
git rev-parse -q --verify HEAD >/dev/null || die "commit your app first"
branch=$(git symbolic-ref -q --short HEAD) || die "check out a branch first"
git diff --cached --quiet || die "commit or unstage your staged changes first"

app=$(basename "$root")
org=$(printf %s "${1:-$app}" | tr '[:upper:]' '[:lower:]')
[[ $org =~ ^[a-z0-9]+(-[a-z0-9]+)*$ && ${#org} -le 39 ]] ||
  die "'$org' is not a valid org name; pass one as an argument"
user=$(gh api user --jq .login)
site=$org/$org.github.io
url=https://$org.github.io

if git remote get-url origin >/dev/null 2>&1; then
  src=$(gh repo view "$(git remote get-url origin)" --json nameWithOwner --jq .nameWithOwner)
  new_src=
else
  src=$user/$app
  new_src=1
fi
[[ $(printf %s "$src" | tr '[:upper:]' '[:lower:]') != "$site" ]] || die "origin is already the deploy repo"

cat <<PLAN
Source:  $src (branch $branch)${new_src:+  [new, PUBLIC]}
Deploy:  $site  [PUBLIC, main is overwritten]
URL:     $url
The full git history of $branch will be public.
PLAN
read -r -p "Continue? [y/N] " ok
[[ $ok == [yY]* ]] || exit 1

is_owner() { [[ $(gh api "user/memberships/orgs/$org" --jq .role 2>/dev/null) == admin ]]; }
if ! is_owner; then
  gh api "users/$org" >/dev/null 2>&1 && die "the name '$org' is taken and you don't own it"
  step "Create a free org named '$org' here (GitHub has no API for this):"
  echo "    https://github.com/account/organizations/new?plan=free"
  read -r -p "Press Enter when done. "
  is_owner || die "you are not an owner of '$org'"
fi

if ! gh repo view "$site" >/dev/null 2>&1; then
  step "Creating $site"
  gh repo create "$site" --public --add-readme --disable-issues --disable-wiki \
    --homepage "$url" --description "Deployed from https://github.com/$src"
fi

if [[ $new_src ]]; then
  step "Creating $src"
  gh repo create "$src" --public --source=. --remote=origin --homepage "$url"
else
  gh repo edit "$src" --homepage "$url"
fi

# The source repo no longer needs Pages of its own.
wf=.github/workflows/deploy-pages-org.yml
old_wf=$(git grep -l 'actions/deploy-pages' -- .github/workflows | grep -vxF "$wf" || true)
old_url=$(gh api "repos/$src/pages" --jq .html_url 2>/dev/null) || old_url=
retire=
if [[ $old_wf || $old_url ]]; then
  echo "$src has its own Pages setup:"
  [[ -z $old_url ]] || echo "  site, will go offline:   $old_url"
  [[ -z $old_wf ]] || printf '%s\n' "$old_wf" | sed 's/^/  workflow, will be deleted: /'
  read -r -p "Remove it once $url is deployed? [y/N] " ok
  if [[ $ok == [yY]* ]]; then retire=1
  elif [[ $old_wf ]]; then echo "warning: the old workflow will also run in $site" >&2; fi
fi

step "Installing deploy key"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
title="deploy from $src"
old=$(gh api "repos/$site/keys" --jq ".[] | select(.title == \"$title\") | .id")
ssh-keygen -q -t ed25519 -N '' -C "$title" -f "$tmp/key"
add_key() { gh repo deploy-key add "$tmp/key.pub" --repo "$site" --allow-write --title "$title"; }
if ! add_key; then
  echo "New orgs have deploy keys disabled. Under 'Deploy keys' here, click Enabled, then Save:"
  echo "    https://github.com/organizations/spotspit/settings/deploy_keys"
  read -r -p "Press Enter to retry. "
  add_key || die "could not add the deploy key to $site"
fi
gh secret set DEPLOY_KEY --repo "$src" < "$tmp/key"
for id in $old; do gh api -X DELETE "repos/$site/keys/$id"; done

step "Adding workflow"
mkdir -p .github/workflows
branches='["main"]'   # the deploy repo always uses main
[[ $branch == main ]] || branches="[\"main\", \"$branch\"]"
cat > "$wf" <<YAML
name: Deploy to $org.github.io
on:
  push:
    branches: $branches
  workflow_dispatch:
permissions: {}
concurrency:
  group: pages-org
  cancel-in-progress: false
jobs:
  # Runs in the source repo: copy the branch to the deploy repo.
  mirror:
    if: github.repository == '$src'
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - env:
          KEY: \${{ secrets.DEPLOY_KEY }}
        run: |
          install -m 600 /dev/null ~/key
          echo "\$KEY" > ~/key
          export GIT_SSH_COMMAND="ssh -i ~/key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
          git push --force git@github.com:$site.git HEAD:refs/heads/main
  # Runs in the deploy repo: publish to Pages.
  deploy:
    if: github.repository == '$site'
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pages: write
      id-token: write
    environment:
      name: github-pages
      url: \${{ steps.deployment.outputs.page_url }}
    steps:
      - uses: actions/checkout@v4
      - uses: actions/configure-pages@v5
      - uses: actions/upload-pages-artifact@v3
        with:
          path: .
      - id: deployment
        uses: actions/deploy-pages@v4
        with:
          reporting_interval: 500
YAML
git add -f "$wf"
[[ -z $retire || -z $old_wf ]] || while IFS= read -r f; do git rm -q -- "$f"; done <<< "$old_wf"
git diff --cached --quiet || git commit -q -m "Deploy to $org.github.io"

step "Configuring Pages"
# GitHub may enable Pages by itself at any point, so try update, create, update.
# shellcheck disable=SC2069  # capture stderr only
pages() { gh api -X "$1" "repos/$site/pages" -f build_type=workflow 2>&1 >/dev/null; }
pages PUT >/dev/null || pages POST >/dev/null || err=$(pages PUT) ||
  die "could not configure Pages on $site: $err"

step "Publishing"
GIT_SSH_COMMAND="ssh -i '$tmp/key' -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
  git push -q --force "git@github.com:$site.git" HEAD:refs/heads/main
git push -q -u origin "$branch" ||
  die "push to $src failed. If it mentions 'workflow' scope: gh auth refresh -s workflow, then re-run"

step "Waiting for the deploy"
result=
for _ in {1..60}; do
  result=$(gh run list -R "$site" -w "$(basename "$wf")" -c "$(git rev-parse HEAD)" -L 1 \
    --json conclusion --jq '.[].conclusion' 2>/dev/null) || result=
  [[ -z $result ]] || break
  sleep 1
done
[[ $result == success ]] ||
  die "deploy result: ${result:-none after 5 minutes}. Check: gh run list -R $site"

if [[ $retire && $old_url ]]; then
  step "Turning off Pages on $src"
  gh api -X DELETE "repos/$src/pages"
fi
echo "Done: $url"
