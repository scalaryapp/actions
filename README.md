# Scalary GitHub Actions

Composite GitHub Actions for building and pushing [Scalary](https://scalary.com) apps from CI.

## `setup-scy`

Installs the `scy` CLI and the Scalary Docker credential helper, and signs the
job in to Scalary as your repository's workload identity. The job proves who it
is with a GitHub ID token on every run, so there is no Scalary secret to store.
The default install is the `scy` release this version of the action pins, and
it is checked against SHA-256 values committed in the action before anything is
installed.

Copy the workload identity from the app's Source settings into the `identity`
input. Supply the organization ID from the organization's Settings page as `org-id`.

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
      - uses: scalaryapp/actions/setup-scy@v1
        with:
          identity: scid_wi_...
          org-id: ${{ vars.SCALARY_ORG_ID }}
      - run: scy bundle --app api
```

The job needs `id-token: write`: that is how it gets the GitHub ID token it
signs in with.

### Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `identity` | yes | — | The workload identity this job signs in as, shown in the app's Source settings. |
| `org-id` | yes | — | The ID of the Scalary organization this job builds for, shown on the organization's Settings page. |
| `host` | no | `scalary.com` | The Scalary host to sign in to. |
| `version` | no | the pinned release | The `scy` release to install, such as `0.0.46`. It is checked against that release's published SHA-256 sums. |

### Compatibility

- Linux and macOS runners, X64 and ARM64.

## `scy-bundle`

Installs the `scy` CLI and the Scalary Docker credential helper, then runs
`scy bundle` to push your container images and app bundle for the checked-out
commit.

### Quick start (workload identity)

Copy the workload identity ID from your app's Source settings and the
organization ID from your organization's Settings page. Use a fresh runner.
The action installs a checksum-verified version of scy and signs in with the
job's GitHub ID token. Your organization must have workload identity builds
enabled.

Use an ephemeral runner without a saved Scalary CLI configuration. Run
`scy-bundle` before any step that creates a Scalary CLI configuration. A
persistent self-hosted runner can retain this configuration between jobs.
GitHub withholds ID tokens from forked pull requests, so those jobs cannot
sign in with a workload identity.

`scy-bundle` passes `identity` and `org-id` to `setup-scy`. If an error
mentions the setup-scy step's inputs, check those inputs on your `scy-bundle`
step. Workload identity sign-in uses the pinned release and ignores the
service-account inputs.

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
          identity: ${{ vars.SCALARY_WORKLOAD_IDENTITY_ID }}
          org-id: ${{ vars.SCALARY_ORG_ID }}
```

### Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `identity` | workload identity only | — | Workload identity ID from your app's Source settings. Use an ephemeral runner with a fresh Scalary CLI configuration. |
| `org-id` | yes | — | Scalary organisation ID. |
| `account-id` | service account only¹ | — | Scalary account ID. |
| `org-name` | service account only | — | Scalary organisation name. |
| `user-id` | no | — | Service-account sign-in only. Deprecated. Use `account-id`. |
| `auth-type` | no | `auto` | Service-account sign-in only. `auto`, `oidc` or `token`. `auto` uses OIDC when the job can request a GitHub OIDC token and otherwise falls back to `token`. |
| `token` | no | — | Service-account sign-in only. Scalary access token. Used for `auth-type: token`, or for `auth-type: auto` when the job has no OIDC permission. |
| `app` | no | repository name | Application name to bundle under. |
| `host` | no | `scalary.com` | Scalary remote host. |
| `scy-version` | no | `latest` | Service-account sign-in only. `scy` release version to install. |
| `extra-args` | no | — | Extra arguments passed to `scy bundle`, e.g. `--push-bundle=false --docker-registry-host "nscr.io/..."`. Uses shell-style quoting and leaves variables, globs, and command substitutions literal. |

¹ For service-account sign-in, either `account-id` or the deprecated `user-id` must be set.

### Existing service-account workflows

Leave `identity` unset for service-account sign-in. By default (`auth-type: auto`),
the action uses service-account OIDC when the job can request a GitHub ID token.
Grant the job `id-token: write`.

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

- **Auto (default).** If the job has `id-token: write`, the action uses
  service-account OIDC. Connect your GitHub organisation to Scalary so it
  trusts tokens from your repository. Without that permission it falls back to
  the `token` input, and fails if none is given.
- **Service-account OIDC (strict).** Set `auth-type: oidc` to require
  service-account OIDC. The step fails if the job cannot request an OIDC token.
- **Token.** Set `auth-type: token` and pass `token` to use a long-lived
  access token. This works on self-hosted runners without OIDC.

  ```yaml
      - uses: scalaryapp/actions/scy-bundle@main
        with:
          auth-type: token
          token: ${{ secrets.SCALARY_TOKEN }}
          account-id: ${{ vars.SCALARY_ACCOUNT_ID }}
          org-id: ${{ vars.SCALARY_ORG_ID }}
          org-name: ${{ vars.SCALARY_ORG_NAME }}
  ```

  Service-account OIDC avoids storing, rotating, and revoking secrets.

### Compatibility

- Linux `x86_64` runners.
