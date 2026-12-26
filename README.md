# pages-org

Hacky workaround to the problem of every webapp owned by a single user
sharing the same domain `<user>.github.io`, and thus the same
localStorage, IndexedDB, cookies, etc.

Publishes a `github.com/<user>/<repo>` webapp to `<repo>.github.io`
courtesy of a special-purpose GitHub organization named `<repo>` and a
repo under it named `<repo>/<repo>.github.io`.

## Requirements

- `git`, `ssh-keygen` and [`gh`](https://cli.github.com)
- `gh auth login` completed
- An app in a git repo with at least one commit

## Usage

```bash
cd my-app
/path/to/pages-org.sh [org-name]  # Defaults to current directory name.
```

The script shows its plan and asks for confirmation. It pauses for two browser steps on a new org:

1. Create the org.
2. Enable deploy keys (org Settings → Member privileges → Deploy keys → Enabled → Save). Leave this on; disabling it breaks deploys.

After setup, pushes to the source repo will be copied to the org's deploy repo, where a workflow publishes it to Pages.

If the source repo already uses Pages, the script offers to turn that off and delete its old workflow.

Re-running the script is safe and replaces the deploy key.

## What it sets up

| Where | What |
| --- | --- |
| `<user>/<app>` | Source repo (an existing `origin` is used if present), `DEPLOY_KEY` secret, deploy workflow |
| `<org>/<org>.github.io` | Public deploy repo, write-access deploy key, Pages deployed by GitHub Actions |

## Caveats

- The deploy repo is public and contains the full history of the source branch.
- `main` in the deploy repo is force-pushed on every deploy. Edit only the source repo.
- Files are served as they are. For an app with a build step, add the step to the `deploy` job and set `path` to the output folder. Re-running the script overwrites that edit.

## Troubleshooting

If the push to the source repo fails with a message about `workflow` scope:

```bash
gh auth refresh -s workflow
```

Then re-run the script.

## Removing an app

Delete the org and `.github/workflows/deploy-pages-org.yml`, then remove the `DEPLOY_KEY` secret from the source repo.
