# AGENTS.md - infijar-ansible (Ansible collection repo)

This repo is the `infijar.offsec` Ansible collection: the tool installation
and maintenance logic consumed by the `../infijar` container image. The
mindset here is **tooling maintenance**: every offensive-security tool gets a
small, self-contained per-task installer that is individually addressable,
idempotent, and lint-clean. Tools come and go; the structure stays.

## Repo layout

- `galaxy.yml`, `meta/runtime.yml` - collection metadata
  (`requires_ansible: ">=2.15.0"`).
- `.ansible-lint` - profile `moderate`. The full lint must pass with zero
  findings; run it from the repo root. `var-naming[no-role-prefix]` is
  deliberately skip-listed for the shared interface vars (see Conventions).
- `playbooks/install_tools.yml` - the THIN runtime playbook invoked by the
  `infijar-install` CLI inside a running container. It must NEVER include the
  common role's setup tasks, cleanup, or post_install; it runs only the
  requested tools' per-tool task files plus the shared history rebuild
  (common role `tasks_from: history`). It defines per-role tool lists
  (`netsec_tools`, `appsec_tools`, `cracking_tools`, `forensics_tools`,
  `wordlists_tools`) and `known_tools` (their literal union - the CLI's
  `--list` parses it as plain YAML, no Jinja). Routing: each
  `include_role` passes `role_selected_tools` (the selection intersected
  with that role's list) and is gated on the intersection being non-empty.
- `roles/common` - the unavoidable core every image gets: apt base, shell
  (zsh/oh-my-zsh), language runtimes (pyenv/rvm/asdf/rust/golang), fzf
  aliases, VPN, and the optional desktop (`when: desktop | bool`). It is
  NEVER split into per-tool files. `tasks/history.yml` owns the shell
  history assembly with the user-history marker; `tasks/shell.yml` owns the
  zsh setup incl. the `history-dump` alias.
- `roles/{netsec,appsec,cracking,forensics,wordlists}` - the tool domains.
  Each role's `tasks/main.yml` is only: resolve
  `<role>_effective_selected_tools` (set_fact from `role_selected_tools`
  falling back to `selected_tools`), one runtime-only apt cache refresh
  (`changed_when: false`, gated on a non-empty selection), when-gated
  `include_tasks` per tool, and a fail-on-unknown guard backed by the
  `<role>_known_tools` defaults list.
- `scripts/check-apt-packages.sh` - extracts every apt package name the
  collection installs and checks availability against the live apt index;
  run it inside debian:testing when a package-name removal is suspected.

## The per-tool contract

Every tool lives in `roles/<role>/tasks/<tool>.yml` and follows the nmap
reference (`roles/netsec/tasks/nmap.yml`):

0. **Installation-source priority** (operator policy): (1) build from
   upstream GitHub source - references: john.yml (clone+make), kiterunner.yml
   (clone+go build+symlink), sqlmap.yml (clone+symlink), feroxbuster.yml
   (release asset + noqa'd installer), caido.yml (get_url+unarchive);
   (2) language package manager - references: cewler.yml/geowordlists.yml
   (pipx), wfuzz.yml (pip from cloned tree), gobuster.yml/nuclei.yml
   (asdf go install with shim guards); (3) distro apt as last resort -
   reference nmap.yml; check scripts/check-apt-packages.sh first. Record the
   chosen source in the task file header comment. The skill
   `infijar-new-per-tool` encodes this fully.

1. Task names prefixed `tool | Description` (lint `name[casing]` requires
   the capital after the prefix).
2. apt installs are `state: present`, `install_recommends: false`, plain
   (NO `update_cache` on the install task; the role-level refresh covers
   runtime, the build's base packages cover build).
3. Metadata fetches (`ansible.builtin.uri` for release info) carry
   `changed_when: false` and, for public APIs, `retries: 5` / `delay: 10` /
   `until: status == 200`.
4. Downloads use `get_url`/`unarchive`/`git` with `creates:` guards so a
   rerun that changes nothing reports nothing.
5. History/alias drop-ins: copy with `content: |` to
   `~/.zsh_history.d/<tool>.history` / `~/.zsh_aliases.d/<tool>.zsh`,
   `mode: "0644"`, owner/group `{{ target_user }}`. Content is literal -
   preserve it byte-for-byte when refactoring (mind `|-` vs `|` chomping).
6. Facts: use `ansible_facts['architecture']` / `ansible_facts['env']...`
   (dict form); bare `ansible_*` fact vars are deprecated and warn.
7. Version recording: nmap-style csv via `roles/netsec/tasks/record_tool.yml`
   exists but is currently nmap-only; do not add it to new tools without
   operator approval.

Registering a new tool: create the per-tool file, add the include gate in the
role `main.yml`, add the name to `<role>_known_tools` defaults AND the
playbook's `<role>_tools` AND the literal `known_tools` union. Keep all
three lists in sync (the role guard, routing, and `--list` all depend on
them).

## Conventions

- Shared interface vars (`target_user`, `target_user_home`, `desktop`,
  `burp_community`, `burp_pro`, `pyenv_*`, `rvm_*`) are intentionally
  unprefixed and mirrored into consuming roles' defaults from
  `roles/common/defaults/main.yml` with a keep-in-sync comment. New INTERNAL
  vars must be `<role>_-prefixed` (e.g. `netsec_known_tools`).
- Full-role behavior (empty/undefined `selected_tools`) must stay equivalent:
  same packages, same drop-in bytes. Verify byte-identity after any
  refactor (parse with PyYAML and compare rendered content).
- Latest-upstream by default (unpinned downloads), with recorded versions
  as fallback; exceptions get an explanatory pin comment (see pipx in
  `common/tasks/python.yml`).
- apt task lists: 2-space indent, quoted modes, `become: true` where the
  original had it. No em dashes. No tabs.
- Prefer scripting mechanical work (a small Python/PyYAML script beats
  hand-editing 20 files); verify with the sweep, lint, and syntax-checks.

## Verification (from repo root)

- `ansible-lint` must pass: `HOME=/tmp ANSIBLE_HOME=/tmp/.ansible ansible-lint`
  (the HOME override works around an unwritable ~/.ansible).
- Syntax-check playbooks with ansible-core and static-import scratch plays
  covering each role's `tasks/main.yml`.
- `rtk git status` after refactors: only expected files changed.
- The authoritative runtime test runs operator-side in the built image
  (see ../infijar/AGENTS.md).
