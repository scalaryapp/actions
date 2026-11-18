# Scalary GitHub Actions

Composite GitHub Actions for building and pushing [Scalary](https://scalary.com) apps from CI.

## `scy-bundle`

Installs the `scy` CLI and the Scalary Docker credential helper, configures a
Scalary remote, and runs `scy bundle` to push your container images and app
bundle for the checked-out commit. Run it on every push and pull request so
every commit you might deploy already has a matching bundle.

### Quick start (OIDC)

By default the action authenticates with **GitHub Actions OIDC federation**, so
no long-lived Scalary token is stored on the runner. The job must grant
`id-token: write`:

```yaml
name: Bundle
on:
  push:
    branches: [ "main" ]
  pull_request:
    branches: [ "main" ]
jobs:
  bundle:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
        with:
          ref: ${{ github.event.pull_request.head.sha }}
      - uses: scalaryapp/actions/scy-bundle@main
        with:
          account-id: ${{ vars.SCALARY_ACCOUNT_ID }}
          org-id: ${{ vars.SCALARY_ORG_ID }}
          org-name: ${{ vars.SCALARY_ORG_NAME }}
```

The [Continuous Integration guide](https://docs.scalary.com/guides/ci-bundling)
covers the full setup: creating the CI service account, connecting your GitHub
organisation so Scalary trusts its OIDC tokens, and setting the `vars` above.

### Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `account-id` | yes | — | Scalary account ID. |
| `org-id` | yes | — | Scalary organisation ID. |
| `org-name` | yes | — | Scalary organisation name. |
| `auth-type` | no | `oidc` | `oidc` (GitHub Actions OIDC federation) or `token`. |
| `token` | no | — | Scalary access token. Required for `auth-type: token`; must not be set for `auth-type: oidc`. |
| `app` | no | repository name | Application name to bundle under. |
| `host` | no | `scalary.com` | Scalary remote host. |
| `scy-version` | no | `latest` | `scy` release version to install. |
| `extra-args` | no | — | Extra arguments passed to `scy bundle`, e.g. `--push-bundle=false --docker-registry-host "nscr.io/..."`. Parsed with shell-style quoting; variables, globs, and command substitution are **not** expanded. |

### Authentication

- **OIDC (default).** The job needs `id-token: write`, and your GitHub
  organisation must be connected to Scalary so it trusts tokens from your
  repository. No token input is set.
- **Token (opt-in).** To use a long-lived access token instead — for example on
  a self-hosted runner without OIDC — set `auth-type: token` **explicitly** and
  pass `token`:

  ```yaml
      - uses: scalaryapp/actions/scy-bundle@main
        with:
          auth-type: token
          token: ${{ secrets.SCALARY_TOKEN }}
          account-id: ${{ vars.SCALARY_ACCOUNT_ID }}
          org-id: ${{ vars.SCALARY_ORG_ID }}
          org-name: ${{ vars.SCALARY_ORG_NAME }}
  ```

  Passing a `token` without `auth-type: token` fails with an actionable error,
  so a workflow that still relies on a token never silently switches to OIDC.
  Prefer OIDC where possible — it avoids storing, rotating, and revoking
  secrets.

### Compatibility

- Requires **Python 3.8 or newer** on the runner. GitHub-hosted `ubuntu-*`
  runners satisfy this; self-hosted runners must provide `python3 >= 3.8`.
- Linux `x86_64` runners.
