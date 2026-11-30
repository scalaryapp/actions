# Scalary GitHub Actions

Composite GitHub Actions for building and pushing [Scalary](https://scalary.com) apps from CI.

## `scy-bundle`

Installs the `scy` CLI and the Scalary Docker credential helper, configures a
Scalary remote, and runs `scy bundle` to push your container images and app
bundle for the checked-out commit. Run it on every push and pull request so
every commit you might deploy already has a matching bundle.

### Quick start (OIDC)

By default (`auth-type: auto`) the action authenticates with **GitHub Actions
OIDC federation** whenever the job can request an OIDC token, so no long-lived
Scalary token is stored on the runner. The job must grant `id-token: write`:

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
| `account-id` | yes¹ | — | Scalary account ID. |
| `org-id` | yes | — | Scalary organisation ID. |
| `org-name` | yes | — | Scalary organisation name. |
| `user-id` | no | — | Deprecated: use `account-id`. |
| `auth-type` | no | `auto` | `auto`, `oidc` or `token`. `auto` uses OIDC when the job can request a GitHub OIDC token and otherwise falls back to `token`. |
| `token` | no | — | Scalary access token. Used for `auth-type: token`, or for `auth-type: auto` when the job has no OIDC permission. |
| `app` | no | repository name | Application name to bundle under. |
| `host` | no | `scalary.com` | Scalary remote host. |
| `scy-version` | no | `latest` | `scy` release version to install. |
| `extra-args` | no | — | Extra arguments passed to `scy bundle`, e.g. `--push-bundle=false --docker-registry-host "nscr.io/..."`. Parsed with shell-style quoting; variables, globs, and command substitution are **not** expanded. |

¹ Either `account-id` or the deprecated `user-id` must be set.

### Authentication

- **Auto (default).** If the job has `id-token: write`, the action uses OIDC
  federation and your GitHub organisation must be connected to Scalary so it
  trusts tokens from your repository. Without that permission it falls back to
  the `token` input, and fails if none is given.
- **OIDC (strict).** Set `auth-type: oidc` to require OIDC; the step fails if
  the job cannot request an OIDC token.
- **Token.** To force a long-lived access token — for example on a self-hosted
  runner without OIDC — set `auth-type: token` and pass `token`:

  ```yaml
      - uses: scalaryapp/actions/scy-bundle@main
        with:
          auth-type: token
          token: ${{ secrets.SCALARY_TOKEN }}
          account-id: ${{ vars.SCALARY_ACCOUNT_ID }}
          org-id: ${{ vars.SCALARY_ORG_ID }}
          org-name: ${{ vars.SCALARY_ORG_NAME }}
  ```

  Prefer OIDC where possible — it avoids storing, rotating, and revoking
  secrets.

### Compatibility

- Linux `x86_64` runners.
