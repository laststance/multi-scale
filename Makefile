# multi-scale: build, test, install and run from source.
#
# `make` alone lists the targets. The scripts these targets call are in
# scripts/; each says what it does and why at its top.

SWIFT ?= swift
FORMAT_PATHS := Sources Tests Package.swift

.DEFAULT_GOAL := help
.PHONY: help build test run bundle release install uninstall gates screenshots lint format clean signing-identity

help: ## List the targets
	@echo "multi-scale: make <target>"
	@echo
	@awk 'BEGIN {FS = ":.*## "} /^[a-z]+:.*## / {printf "  %-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: ## Release build of every product (swift build -c release)
	$(SWIFT) build -c release

# With the Command Line Tools alone, SwiftPM needs to be told where Swift
# Testing is; scripts/test-flags.sh prints those flags, and nothing with Xcode.
test: ## Unit tests; need no permissions (swift test)
	MULTI_SCALE_LANGUAGE=en $(SWIFT) test $$(scripts/test-flags.sh) --no-parallel

# A development build is not an app bundle, so it runs under the permission
# grants of the terminal that starts it, not under grants of its own.
# MULTI_SCALE_HOME=/some/folder gives it an isolated state folder.
run: ## Debug build, then the agent in this terminal with its log on stderr
	$(SWIFT) build
	.build/debug/multi-scale agent --foreground --verbose

bundle: build ## Assemble and sign build/multi-scale.app
	scripts/bundle.sh

release: ## Sign, notarize and staple build/multi-scale-<version>.zip
	scripts/release.sh

signing-identity: ## Create the stable local signing identity once
	scripts/signing-identity.sh

install: ## Check tools, restore through an older install, build, install to ~/Applications, open
	@scripts/install.sh

uninstall: ## Restore through the installed build, then remove the app and the link
	@scripts/uninstall.sh

# The live gates drive the product through its own command line against the
# fixture app only. Pass gate names with GATES="..." to run some of them.
gates: ## Debug build, then the live gates (needs both permissions)
	$(SWIFT) build
	.build/debug/multi-scale-gates $(GATES)

screenshots: ## Debug build, then draw every surface in English and Japanese
	$(SWIFT) build
	.build/debug/multi-scale gallery docs/screenshots
	MULTI_SCALE_LANGUAGE=ja .build/debug/multi-scale gallery docs/screenshots-ja

lint: ## Check formatting (swift format lint --strict)
	$(SWIFT) format lint --strict --recursive $(FORMAT_PATHS)

format: ## Format the sources in place (swift format --in-place)
	$(SWIFT) format format --in-place --recursive $(FORMAT_PATHS)

clean: ## Remove .build and build/
	$(SWIFT) package clean
	rm -rf build
