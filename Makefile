# Swoopdrop: one-word entry points. Everything stays inside this folder (.venv, app/build).
PY := .venv/bin/python
CLI := $(PY) -m swoopdrop.cli

.PHONY: app app-debug app-stable brain-only open brain doctor demo dmg dmg-check test test-python test-swift clean help

help:
	@echo "make app         Python brain + Swoopdrop.app in one go (scripts/install.sh)"
	@echo "make app-debug   same, with a faster debug build of the app"
	@echo "make app-stable  same, signed with a local identity so rebuilds keep macOS permissions"
	@echo "make open        open app/build/Swoopdrop.app"
	@echo "make doctor      check permissions, keys and models, with fixes in plain words"
	@echo "make demo        safe dry run in the terminal with the scripted demo model (no key)"
	@echo "make brain       run the brain on ws://127.0.0.1:8765 (the app starts one by itself)"
	@echo "make dmg         dist/Swoopdrop.dmg with the brain inside (scripts/build_dmg.sh)"
	@echo "make dmg-check   mount it and prove the app runs its bundled brain (scripts/check_dmg.sh)"
	@echo "make test        Python tests and Swift tests"
	@echo "make test-protocol  validate protocol schema, brain, and Swift client"
	@echo "make ci          the merge gate: lint, schema, tests with coverage, Swift, security (what CI runs)"
	@echo "make fmt         format Python (ruff) and apply safe lint fixes"
	@echo "make clean       remove .venv and build output"

app:
	scripts/install.sh

app-debug:
	scripts/install.sh --debug

app-stable:
	SWOOPDROP_LOCAL_SIGN=1 scripts/install.sh

brain-only:
	scripts/install.sh --brain

open:
	open app/build/Swoopdrop.app

$(PY):
	scripts/install.sh --brain

brain: $(PY)
	$(CLI) serve

doctor: $(PY)
	$(CLI) doctor

demo: $(PY)
	$(CLI) run --provider fake:demo --decider local --text "show me a dry run"

dmg:
	scripts/build_dmg.sh

dmg-check:
	scripts/check_dmg.sh

test: test-python test-swift

test-python: $(PY)
	$(PY) -m pip install --quiet --disable-pip-version-check -e '.[dev]' 2>/dev/null || uv pip install --quiet --python $(PY) -e '.[dev]'
	$(PY) -m pytest -p no:cacheprovider

test-swift:
	app/scripts/test.sh

clean:
	rm -rf .venv app/build app/.build build/dmg dist

# ---------------------------------------------------------------- protocol tests
# These targets never write the installed app's brain path: `make venv` builds
# .venv for tests only.

.PHONY: venv test-brain test-protocol test-macos

venv:
	@if [ ! -x $(PY) ]; then if command -v uv >/dev/null 2>&1; then uv venv --quiet --python ">=3.11" .venv; else python3 -m venv .venv; fi; fi
	@if command -v uv >/dev/null 2>&1; then uv pip install --quiet --python $(PY) -e '.[dev]'; else $(PY) -m pip install --quiet --disable-pip-version-check -e '.[dev]'; fi

test-brain: venv
	$(PY) -m pytest -p no:cacheprovider

test-protocol: venv
	$(PY) -m pytest -p no:cacheprovider tests/test_protocol_spec.py
	app/scripts/test.sh --filter ProtocolSpecTests

test-macos:
	app/scripts/test.sh

# ---------------------------------------------------------------- CI gate (CONTRIBUTING.md: The merge gate)
# `make ci` runs what CI runs, in this order, and stops at the first problem.
# Each CI job runs one of the ci-* targets below (Windows jobs run the same
# pytest commands directly, since this Makefile uses .venv/bin).
# Tools are pinned and checksum-verified into .tools/ by scripts/ci/tools.sh.
TOOLS_BIN := .tools/bin
TPY := .tools/venv/bin
# Line coverage of the brain on macOS was 81.11% on 15 Dec 2026; the floor
# sits one point under it. Raise it when coverage goes up, never lower it.
# Linux and Windows skip the macOS-only modules, so they report coverage
# without a floor.
COV_FLOOR := 80.11
ifeq ($(shell uname -s),Darwin)
COV_FAIL_UNDER := $(COV_FLOOR)
else
COV_FAIL_UNDER := 0
endif
# Own temp folder: the shared system one is cleaned up by other pytest runs on
# the same machine, which fails tests at setup.
PYTEST_ARGS := -p no:cacheprovider --basetemp .scratch/pytest-tmp
# The public tree's leak scan; the dev repo runs the export check instead (end of file).
LEAK_SCAN = $(TPY)/python scripts/ci/gate.py leaks

.PHONY: ci tools fmt ci-lint ci-types ci-schema ci-python ci-swift ci-security ci-secrets ci-deps ci-workflows ci-leaks

ci: ci-lint ci-schema ci-python ci-swift ci-security
	@echo "make ci: PASS"

tools:
	@scripts/ci/tools.sh

fmt: tools
	$(TPY)/ruff check --fix .
	$(TPY)/ruff format .

# Lint: ruff (rules in pyproject.toml), ruff format; mypy reports only.
ci-lint: tools venv
	$(TPY)/ruff check .
	$(TPY)/ruff format --check .
	@$(MAKE) --no-print-directory ci-types

ci-types: tools venv
	@n=$$($(TPY)/mypy --python-executable $(PY) 2>&1 | grep -c ': error:' || true); \
		echo "mypy (report only, not a gate yet): $$n error(s) in src/"

# The protocol schema is valid JSON Schema and every example in it validates,
# and the brain's frames match it (tests/test_protocol_spec.py).
ci-schema: venv
	$(PY) -m pytest $(PYTEST_ARGS) tests/test_protocol_spec.py

ci-python: venv
	@mkdir -p .scratch/coverage
	$(PY) -m coverage run -m pytest $(PYTEST_ARGS)
	@echo "line coverage (%), floor $(COV_FAIL_UNDER):"
	$(PY) -m coverage report --format=total --fail-under=$(COV_FAIL_UNDER)

ci-security: ci-secrets ci-deps ci-workflows ci-leaks

# Secrets anywhere in the git history (.gitleaksignore lists the one reviewed false positive).
ci-secrets: tools
	$(TOOLS_BIN)/gitleaks detect --source . --no-banner --redact --exit-code 1

# Known vulnerabilities: every exact Python pin (pyproject.toml, all platforms
# and extras), the DMG's hashed brain lock, the CI tools' lock.
ci-deps: tools
	$(TPY)/python scripts/ci/gate.py pins --out .scratch/ci/pins.txt
	$(TPY)/pip-audit --strict --progress-spinner off --no-deps --disable-pip -r .scratch/ci/pins.txt
	@if [ -f scripts/brain-lock.txt ]; then \
		$(TPY)/pip-audit --strict --progress-spinner off --require-hashes --disable-pip -r scripts/brain-lock.txt; fi
	$(TPY)/pip-audit --strict --progress-spinner off --require-hashes --disable-pip -r scripts/ci/requirements-tools.txt

# Workflows: actionlint, zizmor, and our policy (no pull_request_target,
# actions pinned by commit, read-only token by default, a timeout on every
# job, no continue-on-error).
ci-workflows: tools
	$(TOOLS_BIN)/actionlint
	$(TPY)/zizmor --no-progress --min-severity low .github
	$(TPY)/python scripts/ci/gate.py workflows

ci-leaks: tools venv
	$(LEAK_SCAN)

