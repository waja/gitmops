<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Example stacks repository

A template for the private repository that gitmops follows. Copy the contents of
this directory into a repository of your own and replace hosts, stacks and values.
It is an example, not a recommendation for production settings: there is no TLS,
for instance. Traefik and Watchtower mount the Docker socket, which gives them full
control over Docker and with it the host. `:ro` does not change that.

```
hosts/<host>/<stack>/container.conf/
    docker-compose.yml   required
    production.yml       required, may be empty
    .env                 optional, non-secret values only
renovate.json
.gitleaks.toml, .githooks/, .github/   secret check, see below
```

`<host>` is the output of `hostname -s` (or `HOST_NAME` in `gitmops.conf`). A host
only looks at its own directory.

| Stack | Shows |
| --- | --- |
| `host01/traefik` | creates the network `proxy` that other stacks use, healthcheck, port from `.env` |
| `host01/watchtower`, `host02/watchtower` | an empty `production.yml`, only containers with the opt-in label are updated |
| `host01/whoami` | behind Traefik, host name from `.env` |
| `host02/whoami` | the same stack on a host without Traefik, no `.env` |
| `host01/database` | bind mount below `data/`, password from `secrets.env` |

`host01/whoami` needs the network `proxy`. If Traefik fails before it has created the
network, `whoami` fails as well. gitmops does not try the same version of a failed
stack again, not even once Traefik runs. To start `whoami` then, commit a change to
its directory and run gitmops again.

## Paths and secrets

Relative paths start in `$STACK_ROOT/<stack>/`, not in `container.conf/`. `STACK_ROOT`
is set in `gitmops.conf`. With its default `/srv/docker`, `./data/mariadb` is
`/srv/docker/database/data/mariadb`.

`secrets.env` never belongs in this repository. Create it on the host before the
first deployment, but after `gitmops adopt`, as `$STACK_ROOT/<stack>/secrets.env`,
owner root, mode 0600. For `database`:

```
MARIADB_PASSWORD=...
MARIADB_ROOT_PASSWORD=...
```

`secrets.env` is used in two ways that do not replace each other:

- **`--env-file secrets.env`** fills placeholders such as `${MARIADB_PASSWORD}` in the
  Compose files. gitmops adds this option by itself if the file exists. The variables
  do not reach the container unless the Compose files pass them on.
- **`env_file: secrets.env`** in a service hands all variables of the file to its
  container. It does not fill placeholders. `database` uses this.

Do not commit secrets in `.env`.

## Secret check

[gitleaks](https://github.com/gitleaks/gitleaks) looks for passwords and keys, twice:

- `.githooks/pre-commit` refuses the commit, before anything leaves your machine.
- `.github/workflows/check.yml` checks every push, in case the hook was missing or
  skipped. By then the secret is already on GitHub. It uses the rules of the pushed
  branch, so look closely at changes to `.gitleaks.toml`, `.gitleaksignore` and
  `.github/` before you merge them.

If others can push as well, list `/.github/`, `/.githooks/`, `/.gitleaks.toml` and
`/.gitleaksignore` with yourself as owner in `.github/CODEOWNERS`. Then add a ruleset
for the branch that requires pull requests, the check `secrets` and a review from Code
Owners (private repositories need a paid GitHub plan for this).

Install gitleaks 8.30.1 from its
[releases](https://github.com/gitleaks/gitleaks/releases), then enable the hook once
per clone. Git never does that by itself:

```
git config core.hooksPath .githooks
```

Check a stack before you copy it here. Run this in your clone; it prints file and
line, not the values:

```
gitleaks dir --config .gitleaks.toml --redact \
  --report-format template --report-template .githooks/report.tmpl --report-path - \
  /srv/docker/<stack>/container.conf
```

`.gitleaks.toml` goes by names: any value of a variable with `PASS`, `SECRET`,
`TOKEN`, `KEY` or the like in its name is refused. So:

- A password in a variable with a harmless name, such as `DB_LOGIN`, is **not**
  found unless it looks like a known key. The same goes for `true` as a value, and for values that contain `false`
  or end in `null`, which gitleaks always lets through. After an option such as
  `--password`, a separate value that starts with `-` counts as the next option. If
  the value is on the line after its name, it is only found when both lines are new.
  Of the short options only `-p` of MySQL and MariaDB and `-a` of `redis-cli` are
  known. Read every file before its first commit.
- `KEYCLOAK_URL` is a false alarm. Append `# gitleaks:allow` to such a line.

### If the CI check finds something

1. Change that password or key first. It has left your machine, so treat it as known
   to others. This is the only step that really helps.
2. Move the new value to `secrets.env`. Deleting the line does not make the check
   pass, it reads the history as well.
3. Add the `Fingerprint` from the report to a file `.gitleaksignore`. That **only
   hides the finding**. The old value stays in the Git history, readable for everyone
   with access to the repository.

Removing it from the history is a separate step and rarely needed once the old value
is worthless. It means rewriting all commits since then with a tool like
[git-filter-repo](https://github.com/newren/git-filter-repo) and a force push.
Existing clones and GitHub itself can still hold the old commits, see
[GitHub's instructions](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository).
gitmops only fast-forwards, so every host then reports `fetch_failed` until you
delete its local clone (`/var/lib/gitmops/repo`); the next run clones again.

## Image versions and Renovate

The tag of an image and the Watchtower label decide where its updates come from:

| Tag | Label | Updates | In this example |
| --- | --- | --- | --- |
| exact, `13.1.2` | no | all through Git, as pull requests from Renovate | `database`, `watchtower` |
| minor version, `v3.8` | yes | patch releases by Watchtower, newer minor and major versions through Git | `traefik`, `whoami` |
| `latest` or `stable` | yes | everything by Watchtower, Renovate skips such tags | not used |

The shorter the tag, the more arrives without anyone looking at it. Even a patch
release can break something. With `latest`, major versions arrive the same way.

`renovate.json` keeps the versions in Git up to date:

- `production.yml` is searched as well. By default Renovate only looks at
  `compose*.yml` and `docker-compose*.yml`.
- An image used on several hosts gets one pull request for all of them. That is
  Renovate's default and needs no rule.
- Patch updates are merged automatically once they are 2 days old. Minor and major
  updates wait for you.
- Database images are never merged automatically. The rule matches image names, so
  add yours if it is missing. It has to stay the last rule.

Two things to know before you rely on automatic merging:

- Renovate only merges a branch with at least one passing status check. The secret
  check above is one, but it says nothing about whether the new image works. On
  GitHub, also make the check `secrets` required for the branch. Otherwise GitHub can
  merge before it has finished, or although it failed.
- The age of a release is only known for images on Docker Hub. Patch updates from
  other registries, such as `ghcr.io`, stay pending in Renovate's dependency
  dashboard until you approve them.

Whatever is merged gets deployed as root on your hosts, so protect the branch.

## Watchtower next to gitmops

Watchtower changes containers without a commit, so for the containers it may touch,
Git does not say exactly what is running:

- It keeps the tag from the Compose file and acts when that tag points to a new image.
  With `v3.8` that is every patch release, with an exact version only a rebuild.
- It checks at an interval, once a day by default, and can replace the container at
  the next check. gitmops does not notice, because nothing changed in Git: there is no
  deployment, no health check by gitmops and no entry in `gitmops status`.
- Going back in Git does not bring the old image back, the tag now points to the new
  one. To get away from a broken release, commit the exact version that worked.
- A deployment by gitmops pulls the tag again, so it can bring a newer image as well.

Only containers with the label `com.centurylinklabs.watchtower.enable: "true"` are
updated. Set it on stateless containers whose failure you can live with for a while,
never on databases. In this example that is `whoami` and `traefik`: a broken Traefik
release takes down the access to everything behind it. If every change has to come from
Git, use exact versions and leave the `watchtower` stack out; gitmops does not need it.
