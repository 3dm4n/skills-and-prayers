.PHONY: help check-pray test shellcheck rubycheck check-public check install plan verify publish release

# Not a bare `pray`: on some setups that resolves to an older, unrelated gem.
PRAY ?= $(HOME)/.cargo/bin/pray
# pray records $USER as the catalog signer.
SIGNER ?= 3dm4n

.DEFAULT_GOAL := help

help:
	@echo "make test          run every package's *.test.sh"
	@echo "make shellcheck    shellcheck every package shell script"
	@echo "make rubycheck     ruby -wc every package Ruby file"
	@echo "make check-public  scan packages for home paths and email addresses"
	@echo "make check         test, shellcheck, rubycheck, check-public"
	@echo "make install       resolve Prayfile.lock"
	@echo "make plan          preview"
	@echo "make verify        checksum and lock checks"
	@echo "make publish       write prayers/v1 from packages/"
	@echo "make release       check, install, publish, verify"

check-pray:
	@command -v $(PRAY) >/dev/null 2>&1 || { \
		echo "pray not found at $(PRAY); install with: cargo install pray-cli --locked"; \
		exit 1; \
	}

test:
	@status=0; \
	for t in $$(git ls-files 'packages/*.test.sh'); do \
		echo "# $$t"; bash "$$t" || status=1; \
	done; \
	exit $$status

shellcheck:
	git ls-files 'packages/*.sh' | xargs -r shellcheck -x -S warning

rubycheck:
	@status=0; \
	for f in $$(git ls-files 'packages/*.rb'); do \
		ruby -wc "$$f" >/dev/null || status=1; \
	done; \
	exit $$status

check-public:
	@! git grep -n -I -E '/(home|Users)/[a-z]|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}' -- packages README.md

check: test shellcheck rubycheck check-public

install: check-pray
	$(PRAY) --no-input install

plan: check-pray
	$(PRAY) --no-input plan

verify: check-pray
	$(PRAY) --no-input verify

publish: check-pray
	USER=$(SIGNER) $(PRAY) --no-input publish

release: check install publish verify
