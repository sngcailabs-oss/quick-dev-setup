# Convenience targets. Nothing here is required: each target is a one-liner
# you can also type. `make` on its own prints this list.

SHELL := /bin/bash
.PHONY: help test test-sh lint lint-actions parity schema installers installers-update release-check audit dry-run catalog clean

help:
	@echo "devsetup"
	@echo
	@echo "  make test         run the self-test harness for this platform"
	@echo "  make lint         shellcheck (bash) or a parse check (Windows)"
	@echo "  make lint-actions actionlint the GitHub workflows (if installed)"
	@echo "  make parity       validate catalog.json"
	@echo "  make schema       strict catalog fixtures (installer types, checks)"
	@echo "  make installers   check docs/installers.md is current"
	@echo "  make release-check the release workflow gates"
	@echo "  make catalog      regenerate docs/catalog.md from catalog.json"
	@echo "  make audit        read-only inventory of this machine"
	@echo "  make dry-run      rehearse a standard install, change nothing"
	@echo "  make clean        remove local test artefacts"
	@echo
	@echo "macOS and Linux only; Windows: .\\tools\\selftest.ps1"

ifeq ($(OS),Windows_NT)
PWSH := $(shell where pwsh 2>NUL)
ifeq ($(strip $(PWSH)),)
PWSH := powershell
endif
test:
	$(PWSH) -NoProfile -ExecutionPolicy Bypass -File tools/selftest.ps1
lint:
	$(PWSH) -NoProfile -ExecutionPolicy Bypass -Command "$$e=$$null; [void][System.Management.Automation.Language.Parser]::ParseFile('devsetup.ps1',[ref]$$null,[ref]$$e); if ($$e.Count) { $$e; exit 1 } else { 'parse ok' }"
else
test: lint lint-actions parity schema installers release-check
	./tools/selftest.sh
lint:
	for f in devsetup.sh quick-dev-setup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh; do bash -n "$$f" || exit 1; done
	shellcheck -S warning devsetup.sh quick-dev-setup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh
endif

lint-actions:
	@if command -v actionlint >/dev/null 2>&1; then actionlint; else echo "actionlint not installed; skipping"; fi

parity:
	./tools/check-parity.sh

schema:
	./tools/test-catalog-schema.sh

installers:
	python3 -B tools/audit-installers.py --check

installers-update:
	python3 -B tools/audit-installers.py

release-check:
	./tools/test-release-workflow.sh

catalog:
	./tools/gen-catalog.sh > docs/catalog.md

audit:
	./devsetup.sh --audit

dry-run:
	./devsetup.sh --dry-run --yes --preset standard

clean:
	rm -rf sandbox pwsh shellcheck-v* *.tar.xz *.tar.gz
