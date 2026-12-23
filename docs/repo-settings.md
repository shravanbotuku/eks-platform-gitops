# GitHub repository settings

Settings live outside git, so they are written down here and applied with the GitHub CLI by the repo owner.
Run each command as the owner (`gh auth status` first). `OWNER/REPO` is `shravanbotuku/eks-platform-gitops`.

## Merge and general settings

Squash merge only, delete head branches after merge, no wiki, no projects.

```bash
gh api -X PATCH repos/OWNER/REPO \
  -f description="Platform services, policies and tenancy for a multi-team EKS platform, deployed by ArgoCD" \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -F delete_branch_on_merge=true -F has_wiki=false -F has_projects=false
```

```bash
gh api -X PUT repos/OWNER/REPO/topics \
  -f 'names[]=aws' -f 'names[]=eks' -f 'names[]=gitops' -f 'names[]=argocd' -f 'names[]=kubernetes' \
  -f 'names[]=helm' -f 'names[]=kyverno' -f 'names[]=platform-engineering'
```

## Secret scanning and dependency updates

```bash
gh api -X PATCH repos/OWNER/REPO --input - <<'JSON'
{"security_and_analysis": {
  "secret_scanning": {"status": "enabled"},
  "secret_scanning_push_protection": {"status": "enabled"}}}
JSON
```

```bash
gh api -X PUT repos/OWNER/REPO/vulnerability-alerts
```

```bash
gh api -X PUT repos/OWNER/REPO/automated-security-fixes
```

## Actions

Selected actions only, full-SHA pinning required, read-only default token, workflows cannot approve PRs.
Run them in this order: the allow list can only be set once the mode is `selected` (GitHub answers 409 otherwise).

```bash
gh api -X PUT repos/OWNER/REPO/actions/permissions \
  -F enabled=true -f allowed_actions=selected -F sha_pinning_required=true
```

```bash
gh api -X PUT repos/OWNER/REPO/actions/permissions/selected-actions \
  -F github_owned_allowed=false -F verified_allowed=false \
  -f 'patterns_allowed[]=actions/checkout@*' -f 'patterns_allowed[]=actions/setup-python@*' \
  -f 'patterns_allowed[]=azure/setup-helm@*' -f 'patterns_allowed[]=gitleaks/gitleaks-action@*' \
  -f 'patterns_allowed[]=raven-actions/actionlint@*' -f 'patterns_allowed[]=zizmorcore/zizmor-action@*' \
  -f 'patterns_allowed[]=actions/cache@*' -f 'patterns_allowed[]=actions/github-script@*' \
  -f 'patterns_allowed[]=github/codeql-action/upload-sarif@*'
```

The last three are not in our workflows: they are called from inside `raven-actions/actionlint` (cache,
github-script) and `zizmorcore/zizmor-action` (upload-sarif). The allow list applies to nested actions too, so a
missing one fails the job at "Set up job".

```bash
gh api -X PUT repos/OWNER/REPO/actions/permissions/workflow \
  -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
```

Each time a workflow adds a new third-party action, add it to the allow list above.

## Branch ruleset for `main`

Active, with no bypass actors: block deletion, block force push, linear history, signed commits, pull request
required (squash only, no approval needed, as there is one maintainer), and the required status checks
`yamllint`, `charts`, `policies`, `tenants`, `gitleaks`, `actionlint` and `zizmor`, up to date with `main`. Created with
`gh api -X POST repos/OWNER/REPO/rulesets` once CI had run, so the check names existed.
