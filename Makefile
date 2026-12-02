# pt-unused-indexes
VERSION ?= 0.1.0
COMMIT  := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
BUILD   := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
LDFLAGS := -s -w -X main.Version=$(VERSION) -X main.Commit=$(COMMIT) -X main.Build=$(BUILD)
PLATFORMS := linux/amd64 linux/arm64 darwin/amd64 darwin/arm64

.PHONY: build test test-live cross dist clean

build:
	CGO_ENABLED=0 go build -trimpath -ldflags "$(LDFLAGS)" -o bin/pt-unused-indexes ./cmd/pt-unused-indexes

test:
	go vet ./...
	go test ./...

# Needs a MySQL server, e.g. make test-live DSN=h=127.0.0.1,u=root
test-live:
	PT_UNUSED_INDEXES_TEST_DSN='$(DSN)' go test -count=1 ./...

cross:
	@for p in $(PLATFORMS); do \
		os=$${p%/*}; arch=$${p#*/}; \
		echo "building bin/pt-unused-indexes-$$os-$$arch"; \
		CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build -trimpath -ldflags "$(LDFLAGS)" \
			-o bin/pt-unused-indexes-$$os-$$arch ./cmd/pt-unused-indexes || exit 1; \
	done

# Release files in dist/: the four binaries, a Linux bundle (both Linux binaries and a launcher that picks the
# right one) and SHA256SUMS. The release workflow runs this on a tag; it also works locally.
dist: cross
	rm -rf dist && mkdir -p dist/bundle/pt-unused-indexes-$(VERSION)-linux
	cp bin/pt-unused-indexes-linux-amd64 bin/pt-unused-indexes-linux-arm64 bin/pt-unused-indexes-darwin-amd64 \
		bin/pt-unused-indexes-darwin-arm64 dist/
	cp bin/pt-unused-indexes-linux-amd64 bin/pt-unused-indexes-linux-arm64 README.md LICENSE dist/bundle/pt-unused-indexes-$(VERSION)-linux/
	cp packaging/pt-unused-indexes-launcher.sh dist/bundle/pt-unused-indexes-$(VERSION)-linux/pt-unused-indexes
	chmod 755 dist/bundle/pt-unused-indexes-$(VERSION)-linux/pt-unused-indexes*
	tar -C dist/bundle -czf dist/pt-unused-indexes-$(VERSION)-linux.tar.gz --owner=0 --group=0 pt-unused-indexes-$(VERSION)-linux 2>/dev/null \
		|| tar -C dist/bundle -czf dist/pt-unused-indexes-$(VERSION)-linux.tar.gz pt-unused-indexes-$(VERSION)-linux
	rm -rf dist/bundle
	cd dist && (sha256sum pt-unused-indexes-* 2>/dev/null || shasum -a 256 pt-unused-indexes-*) > SHA256SUMS
	@cat dist/SHA256SUMS

clean:
	rm -rf bin dist
