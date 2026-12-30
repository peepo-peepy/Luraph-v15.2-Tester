# Pending workflows

The workflow in this directory is **not active**. GitHub Actions only runs
files under `.github/workflows/`, so this one sits idle until moved.

Why it is staged here:

- Pushing a file under `.github/workflows/` requires the pushing token to
  carry `workflow` scope.
- `GITHUB_TOKEN` (the default token available to Actions) cannot carry
  `workflow` scope at all — it is a GitHub App installation token with a
  fixed permission set.
- Most personal access tokens are created without the `workflow` scope.

So the scaffold job can commit this file safely (it is not under the
protected path) and you install it once by hand.

## One-time install

From your local clone:

```bash
./install-workflows.sh
git add .github/workflows
git commit -m "install workflows"
git push
