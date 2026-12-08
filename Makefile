.PHONY: build universal install uninstall test sign-setup clean

build:
	@./scripts/build.sh

universal:
	@./scripts/build.sh --arch universal

install:
	@./scripts/install.sh

uninstall:
	@./scripts/uninstall.sh

test:
	@/usr/bin/python3 -m unittest discover -s tests -v

sign-setup:
	@./scripts/setup-signing.sh

clean:
	@rm -rf dist
