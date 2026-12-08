# CLAUDE.md

Personal website built with Docusaurus, managed with pnpm, and deployed to GitHub Pages by `.github/workflows/deploy.yml` on every push to `main`.

- `pnpm start`: local dev server
- `pnpm typecheck`: TypeScript check
- `pnpm build`: production build (what CI runs)

## Toolchain versions

### Principle

Use the latest pnpm release and the latest Node.js LTS, as long as all of these hold:

- Docusaurus builds and runs on them.
- Dependabot supports that pnpm major (check `SUPPORTED_VERSIONS` in [`pnpm_package_manager.rb`](https://github.com/dependabot/dependabot-core/blob/main/npm_and_yarn/lib/dependabot/npm_and_yarn/pnpm_package_manager.rb)).
- Security alerts keep working: `pnpm-lock.yaml` stays a single YAML document (see "Why the pin matters").

### Single source of truth

| Tool | Where it is pinned | Read by |
|---|---|---|
| pnpm | `packageManager` in `package.json` | `pnpm/action-setup` in every workflow, Dependabot |
| pnpm settings (`overrides`, `allowBuilds`, `pmOnFail`) | `pnpm-workspace.yaml` | pnpm, Dependabot |
| Node.js | `node-version` in each workflow under `.github/workflows/`, `engines.node` in `package.json` | CI, and Claude Code cloud sessions through `.claude/hooks/use-ci-node.sh` |

Rules:

- Never add a `version:` input to `pnpm/action-setup`. The pnpm version comes only from `packageManager`, so CI and Dependabot always use the same pnpm.
- Never put pnpm settings in a `"pnpm"` field of `package.json`. pnpm 11+ ignores that field. Settings go in `pnpm-workspace.yaml`.
- Dependency install scripts run only if `allowBuilds` in `pnpm-workspace.yaml` allows them. In CI, a package with a script that is neither allowed nor denied fails the install with `ERR_PNPM_IGNORED_BUILDS`. When that happens, read the script in the installed package. Deny it (`false`) unless the build or dev server actually needs it, and record the reason in a comment. Prove the decision by running `CI=true pnpm install --frozen-lockfile`, then `pnpm build`.
- Keep `pmOnFail: ignore` in `pnpm-workspace.yaml` (see "Why the pin matters"). Because of it, a locally installed pnpm does not switch itself to the pinned version.
- In Claude Code cloud sessions, the SessionStart hook in `.claude/settings.json` installs the CI Node.js major (read from `test-deploy.yml`) and puts it first on `PATH`, because the cloud image puts its own Node.js first. If `node -v` there does not match the workflows, the hook failed; its `[use-ci-node]` message says why. Say so in the PR, and rely on CI as the final check.
- Always run pnpm commands that write `pnpm-lock.yaml` with the pinned version, never with whatever pnpm happens to be installed. A different pnpm major can rewrite the lockfile incompatibly.

  ```sh
  PNPM_VERSION=$(node -p "require('./package.json').packageManager.split('@')[1]")
  npx -y "pnpm@${PNPM_VERSION}" <command>
  ```

  If the local `node_modules` was installed by another pnpm major, run lockfile-only commands (`--lockfile-only`) or work in a clean copy, so pnpm does not ask to delete and reinstall `node_modules`.

### Why the pin matters

Two failures have already happened, or would have happened, here:

- **Lockfile mismatch.** Without `packageManager`, Dependabot regenerates the lockfile with its own bundled pnpm. When that pnpm read the project config differently from CI's pnpm (pnpm 11+ ignores the `"pnpm"` field of `package.json`), it dropped the overrides from the lockfile, and CI failed with `ERR_PNPM_LOCKFILE_CONFIG_MISMATCH`. Any lockfile produced by a mismatched pnpm must be regenerated, not merged.
- **Security alerts silently stop.** With pnpm 12+ and a pinned version, pnpm writes `pnpm-lock.yaml` as two YAML documents: an env lockfile (`packageManagerDependencies`) followed by the dependency graph. GitHub's dependency graph reads only the first document, so it sees no dependencies, and Dependabot alerts and security updates stop without any error. `pmOnFail: ignore` keeps the lockfile a single document. The lockfile must never contain a line that is exactly `---`.

### When to review the pinned versions

Review the pins at each of these triggers. Do not wait for a failure.

1. **Every security remediation run** (see the next section), check whether the pinned pnpm itself is vulnerable:

   ```sh
   gh api "/advisories?ecosystem=npm&affects=pnpm@${PNPM_VERSION}&per_page=100" \
     --jq '.[] | "\(.ghsa_id) \(.severity) \(.summary)"'
   ```

   Any result is a trigger. Dependabot does not raise alerts for the package manager declared in `packageManager`, so this check is the only signal.

   This GitHub API is not available in Claude Code cloud sessions. They can only call repository-scoped endpoints (`repos/{owner}/{repo}/...`), and the call fails with "sessions are bound to their configured repositories". In that case, query the npm registry's bulk advisory endpoint. It serves the same GitHub-reviewed advisories: for pnpm 9.15.9, both sources returned the same 25 advisories.

   ```sh
   curl -s -X POST https://registry.npmjs.org/-/npm/v1/security/advisories/bulk \
     -H 'content-type: application/json' -d "{\"pnpm\":[\"${PNPM_VERSION}\"]}" \
     | node -e 'const d=JSON.parse(require("fs").readFileSync(0)); for (const a of d.pnpm ?? []) console.log([a.severity, a.url, a.title].join("\t"))'
   ```

   No output means there are no advisories. If the request itself fails (non-JSON output or an HTTP error), report that the check could not run. Do not treat a failure as zero.

2. **Every security remediation run**, check whether the CI Node.js version is near or past end of life:

   ```sh
   curl -s https://raw.githubusercontent.com/nodejs/Release/main/schedule.json \
     | node -e 'const s=JSON.parse(require("fs").readFileSync(0)); console.log(s["v26"])'
   ```

   Use the major from the workflows instead of `v26`. A trigger fires when `end` has passed or is less than 90 days away.

3. **Pinned pnpm major no longer receives fixes.** If an advisory for the pinned version lists patched versions only in newer majors, the pinned major is effectively unsupported, and a major upgrade is required rather than a patch bump.

4. **First run of each quarter (January, April, July, October)**: even without advisories, follow the principle. Move pnpm to the latest release (`npm view pnpm version`) and Node.js to the latest LTS (`curl -s https://nodejs.org/dist/index.json`, first entry whose `lts` is not `false`). If a new major is not yet usable under the principle, take the latest patch of the current major instead, and say why in the PR.

### How to upgrade

**Patch or minor within the same pnpm major:** update `packageManager`, regenerate the lockfile with the new version (`install --lockfile-only`), and verify as in step 5 of the remediation procedure. The lockfile diff should be empty or limited to metadata.

**pnpm major upgrade:** this changes how the project is configured. Open a dedicated PR and ask for human review in its description. Check at least the following:

- Dependabot supports the new major (see "Principle"). If it does not, stay on the current major.
- Read the release notes for breaking changes to configuration and lockfile format. `.github/scripts/check-overrides.mjs` reads the overrides with `pnpm config get overrides --json` and strips them from `pnpm-workspace.yaml`, so check that both still work.
- Check `npm view "pnpm@<version>" engines.node`, and upgrade Node.js in the same PR if needed.
- After regenerating the lockfile, confirm that it is still a single YAML document, and that its `overrides:` section still lists every override.
- Confirm that `pnpm install --frozen-lockfile` passes with the new version in CI, and with the pnpm version Dependabot bundles (`PNPM_VERSION` in dependabot-core's `npm_and_yarn/Dockerfile`).

**Node.js upgrade:** change `node-version` in every workflow and `engines.node` together, to the latest LTS line. Check that Docusaurus supports it (`npm view @docusaurus/core engines.node`). Then run the full verification, including `pnpm start`.

## Security alert remediation

This procedure is meant to run unattended, for example as a daily scheduled task after Dependabot's 09:00 JST run. It fixes what Dependabot could not, and the result is a pull request for a human to review.

### Hard rules

- Never merge a pull request, push to `main`, dismiss an alert, or close an issue. A human decides.
- Never use `--no-frozen-lockfile` in CI, and never commit a lockfile written by a pnpm other than the pinned one.
- Never remove an entry from `overrides` in `pnpm-workspace.yaml` unless `.github/scripts/check-overrides.mjs` reports it as removable.
- Create at most one remediation PR per run. If a PR from an earlier run is still open, update its branch instead of opening a new one.
- Write PR titles, bodies and commit messages in English, using conventional prefixes (`fix(deps):`, `chore(deps):`, `fix(ci):`).

### 1. Collect

Start from an up-to-date `main`.

```sh
gh api --paginate 'repos/{owner}/{repo}/dependabot/alerts?state=open&per_page=100' \
  --jq '.[] | [.number, .dependency.package.name, .security_advisory.severity,
               .security_vulnerability.vulnerable_version_range,
               (.security_vulnerability.first_patched_version.identifier // "none")] | @tsv'
```

In Claude Code cloud sessions this returns 403 ("Resource not accessible by integration"), because the Claude GitHub App cannot read Dependabot alerts. This is expected. Fall back to `pnpm audit`, which uses the same GitHub-reviewed advisories. On the lockfile from before #48, it reported the same 15 vulnerabilities as Dependabot: same packages, same severities.

```sh
npx -y "pnpm@${PNPM_VERSION}" audit --json \
  | node -e 'const d=JSON.parse(require("fs").readFileSync(0)); for (const a of Object.values(d.advisories ?? {})) console.log([a.module_name, a.severity, a.vulnerable_versions, a.patched_versions, a.url].join("\t"))'
```

`pnpm audit` exits non-zero when it finds vulnerabilities, so judge by the output, not the exit code. With this fallback, use `vulnerable_versions` and `patched_versions` wherever the steps below say `vulnerable_version_range` and `first_patched_version`. Say in the PR that alerts came from `pnpm audit`, and refer to advisories by their GHSA URL instead of an alert number.

Also run the two toolchain checks from "When to review the pinned versions".

If nothing is found, stop: no branch, no PR.

### 2. Triage each alert

- If an open Dependabot PR already updates the package and its checks pass, leave it to Dependabot (patch and minor updates are auto-merged).
- If a Dependabot PR for it failed or was closed as "no longer updatable", handle the alert here.
- If no patched version exists (`first_patched_version` is `none`), do not try to fix it. List it in the PR body under "Not fixed" with the advisory link.

### 3. Fix, in this order of preference

1. **Lockfile-only update** (transitive dependency, upstream range already allows the patched version):

   ```sh
   npx -y "pnpm@${PNPM_VERSION}" update <pkg...> --depth Infinity --lockfile-only --ignore-scripts
   ```

2. **Direct dependency:** bump the range in `package.json`. A major bump of a direct dependency needs human review: open the PR, but call it out at the top of the description.

3. **Override** (upstream pins a range that excludes the patched version; find the parent with `pnpm why <pkg>`): add `<pkg>: "^<first patched version>"` to `overrides` in `pnpm-workspace.yaml` (keep keys sorted), then `install --lockfile-only`. If the override crosses a major, or a minor in `0.x`, compare the old and new package contents (`npm pack <pkg>@<version>`, then diff `lib/`), and say whether it affects the production build or only the dev server.

### 4. Check the lockfile

- The file is a single YAML document: no line is exactly `---`, and there is no `packageManagerDependencies`.
- The `overrides:` section at the top of `pnpm-lock.yaml` lists every entry of `overrides` in `pnpm-workspace.yaml`.
- The diff contains only the intended packages and what they pull in. Unrelated churn, such as new `libc:` fields everywhere, means the wrong pnpm wrote the file: discard it and regenerate.

### 5. Verify

Run the verification in a clean copy installed with the pinned pnpm:

```sh
npx -y "pnpm@${PNPM_VERSION}" install --frozen-lockfile
npx -y "pnpm@${PNPM_VERSION}" typecheck
npx -y "pnpm@${PNPM_VERSION}" build
node .github/scripts/check-overrides.mjs   # needs the pinned pnpm on PATH
```

For every alert being fixed, confirm that no resolved version of the package in `pnpm-lock.yaml` still satisfies the alert's `vulnerable_version_range`. Compare with semver; do not compare strings. Then rerun the `pnpm audit` command from step 1. The fixed advisories must no longer appear. If a change affects the dev server (for example `webpack-dev-server`, `sockjs`, `ws`), also check that `pnpm start` serves HTTP 200.

### 6. Open the pull request

Use the branch `fix/security-alerts-YYYYMMDD`, and put these in the body:

- A table: package, before, after, method (lockfile update, direct bump or override), alert numbers and severities.
- For every new override or direct major bump: why it was needed, and the compatibility notes from step 3.
- Toolchain findings (vulnerable pnpm, Node.js near end of life), with the recommended upgrade, even when this PR does not do it.
- "Not fixed" alerts and why.
- The verification that was run, and its results.
