# Scalary GitHub Actions

Composite GitHub Actions for building and pushing [Scalary](https://scalary.com) apps from CI.

## `setup-scy`

Installs the `scy` CLI and the Scalary Docker credential helper, and signs the
job in to Scalary as your repository's workload identity. The job proves who it
is with a GitHub ID token on every run, so there is no Scalary secret to store.

You choose the `scy` release with the required `version` input. See
[Choosing the scy release](#choosing-the-scy-release).

Copy the workload identity from the app's Source settings into the `identity`
input.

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
          ref: ${{ github.event.pull_request.head.sha || github.sha }}
      - uses: scalaryapp/actions/setup-scy@v1
        with:
          identity: scid_wi_...
          version: 0.0.51
      - run: scy bundle --app api --revision ${{ github.event.pull_request.head.sha || github.sha }}
```

A monorepo signs in once and bundles each app:

```yaml
    steps:
      - uses: actions/checkout@v4
        with:
          ref: ${{ github.event.pull_request.head.sha || github.sha }}
      - uses: scalaryapp/actions/setup-scy@v1
        with:
          identity: scid_wi_...
          version: 0.0.51
      - run: scy bundle --app a --revision ${{ github.event.pull_request.head.sha || github.sha }}
      - run: scy bundle --app b --revision ${{ github.event.pull_request.head.sha || github.sha }}
```

The job's workload identity determines the organization, so there is no organization input. Each app's Source
settings must allow builds by the same workload identity.

The job needs `id-token: write`: that is how it gets the GitHub ID token it
signs in with.

After this step, `scy` and the Scalary Docker credential helper sign in as the
workload identity, even on a runner that has a Scalary account saved with
`scy auth login`. `setup-scy` leaves that saved account
(`~/.scalary/scalary-cli.toml`) as it is. You can use `setup-scy` on persistent
self-hosted runners, and in more than one step or job.

If a later step saves a remote, for example with `scy auth login`, `scy` uses
that remote until the next `setup-scy` step. Each `setup-scy` step signs in as
the identity it names, whatever earlier steps saved, and anything saved this
way lasts only for that job.

### Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `identity` | yes | — | The workload identity this job signs in as, shown in the app's Source settings. |
| `host` | no | `scalary.com` | The Scalary host to sign in to. |
| `version` | yes | — | The `scy` release to install: an exact version such as `0.0.51` or `0.0.52-rc.1`, or `latest`. See [Choosing the scy release](#choosing-the-scy-release). |

### Compatibility

- Linux and macOS runners, X64 and ARM64.

## `scy-bundle`

Installs the `scy` CLI and the Scalary Docker credential helper, then runs
`scy bundle` to push your container images and app bundle for the checked-out
commit.

### Quick start (workload identity)

Copy the workload identity ID from your app's Source settings.
The action installs a checksum-verified version of scy and signs in with the
job's GitHub ID token. Your organization must have workload identity builds
enabled.

`scy-bundle` signs in through `setup-scy`, so the same applies: the job signs
in as the workload identity even if the runner has a saved Scalary account, and
that account is left as it is.
GitHub withholds ID tokens from forked pull requests, so those jobs cannot
sign in with a workload identity.

`scy-bundle` passes `identity`, `host` and the required `scy-version` to `setup-scy`.
If an error mentions the setup-scy step's inputs, check those inputs on your
`scy-bundle` step. You choose the `scy` release with the required `scy-version` input, in
either sign-in mode. See [Choosing the scy release](#choosing-the-scy-release).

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
          scy-version: 0.0.51
```

### Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `identity` | workload identity only | — | Workload identity ID from your app's Source settings. |
| `org-id` | service-account only | — | Service-account sign-in only. Scalary organisation ID. |
| `account-id` | service account only¹ | — | Scalary account ID. |
| `org-name` | service account only | — | Scalary organisation name. |
| `user-id` | no | — | Service-account sign-in only. Deprecated. Use `account-id`. |
| `auth-type` | no | `auto` | Service-account sign-in only. `auto`, `oidc` or `token`. `auto` uses OIDC when the job can request a GitHub OIDC token and otherwise falls back to `token`. |
| `token` | no | — | Service-account sign-in only. Scalary access token. Used for `auth-type: token`, or for `auth-type: auto` when the job has no OIDC permission. |
| `app` | no | repository name | Application name to bundle under. |
| `host` | no | `scalary.com` | Scalary remote host. |
| `scy-version` | yes | — | The `scy` release to install: an exact version such as `0.0.51` or `0.0.52-rc.1`, or `latest`. See [Choosing the scy release](#choosing-the-scy-release). |
| `extra-args` | no | — | Extra arguments passed to `scy bundle`, e.g. `--push-bundle=false --docker-registry-host "nscr.io/..."`. Uses shell-style quoting and leaves variables, globs, and command substitutions literal. |

¹ For service-account sign-in, either `account-id` or the deprecated `user-id` must be set.

### Existing service-account workflows

Leave `identity` unset for service-account sign-in. By default (`auth-type: auto`),
the action uses service-account OIDC when the job can request a GitHub ID token.
Grant the job `id-token: write`.

This holds even if an earlier step in the same job signed in with a workload
identity: the step signs in with the service account, and later `scy` steps use
the service account too, until the next `setup-scy` step.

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
          scy-version: 0.0.51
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
          scy-version: 0.0.51
  ```

  Service-account OIDC avoids storing, rotating, and revoking secrets.

### Compatibility

- Linux `x86_64` runners.

## Choosing the scy release

Both actions require you to name the `scy` release they install: `version` on
`setup-scy`, `scy-version` on `scy-bundle`. There is no default, so the choice
is always visible in your workflow.

Workload identity sign-in requires scy 0.0.51 or later, even when you choose `latest`.

- **An exact version**, such as `0.0.51` or a release candidate such as
  `0.0.52-rc.1`. The job installs the same `scy` on every run until you change
  the value. Use this for any job that holds credentials or pushes images, and
  upgrade by changing the version in a reviewed pull request.
- **`latest`**, the newest published release. The job picks up each new release
  without a change to your workflow, so a new release can change how the job
  behaves.

Either way, the action downloads that release's `SHA256SUMS` file and checks the
archive against it before it installs anything.

A missing or malformed value stops the job before anything is downloaded:

```text
::error::scy-version is required: set it to an exact version such as 0.0.51 (recommended for credentialed CI) or to 'latest'
```

Scalary's internal CI, which holds credentials, must use an exact version and
upgrade it by pull request.
