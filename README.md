# actions

GitHub Actions published by Scalary.

## scy-bundle

Installs `scy`, configures a Scalary remote, and runs `scy bundle` for the
checked-out commit. See the [Continuous Integration guide](https://docs.scalary.com/guides/ci-bundling)
for a full workflow.

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: actions/checkout@v4
  - uses: scalaryapp/actions/scy-bundle@<full commit SHA>
    with:
      account-id: ${{ vars.SCALARY_ACCOUNT_ID }}
      org-id: ${{ vars.SCALARY_ORG_ID }}
      org-name: ${{ vars.SCALARY_ORG_NAME }}
```

### Pin the action

The job that runs this action can mint an OIDC token for your Scalary
account, so pin the action to a full commit SHA (or to a release tag once one
is published) rather than `@main`. A pinned workflow runs only the code you
reviewed; `@main` runs whatever is on the branch the next time the job runs.

### Authentication

- `auth-type: oidc` (the default) uses GitHub's OIDC federation. No Scalary
  secret is stored in GitHub. The job needs `id-token: write`.
- `auth-type: token` uses a long-lived Scalary access token passed as
  `token`, for runners without OIDC, such as some self-hosted runners.
  Passing a `token` without `auth-type: token` fails the step instead of
  ignoring the token.

The action writes its Scalary configuration to `~/.scalary/scalary-cli.toml`,
readable only by the runner's user (0600 in a 0700 directory), and removes it
when the action finishes, whether or not the bundle succeeded. Later steps in
the job can't use `scy` with that configuration.

### extra-args

`extra-args` is passed to `scy bundle` as extra arguments. It is split like
shell words, so quotes group words (`--docker-registry-host "nscr.io/a b"`),
but nothing in it is expanded or run: `$VAR`, `$(...)`, backticks, `;` and
globs reach `scy` as literal text. An unmatched quote fails the step.

### Testing

`bash scy-bundle/test/selftest.sh` runs the action's scripts against a stub
`scy` in a throwaway home directory. It needs Python 3.11 or later (set
`PYTHON` to choose the interpreter). CI runs it with shellcheck on every pull
request.
