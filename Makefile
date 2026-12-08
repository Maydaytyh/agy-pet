.PHONY: build universal install uninstall test sign-setup sign-remove clean

build:
	@./scripts/build.sh

universal:
	@./scripts/build.sh --arch universal

install:
	@./scripts/install.sh

uninstall:
	@./scripts/uninstall.sh

test:
	@/usr/bin/python3 -m py_compile hooks/pet-hook.py
	@bash -n scripts/*.sh
	@/usr/bin/python3 -m unittest discover -s tests -v

sign-setup:
	@./scripts/setup-signing.sh

sign-remove:
	@./scripts/remove-signing.sh

clean:
	@rm -rf dist
