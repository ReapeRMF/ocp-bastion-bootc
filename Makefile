.PHONY: help lint test build-image build-iso build-qcow2 build-raw bundle-offline clean

BASE_IMAGE ?= quay.io/centos-bootc/centos-bootc:stream9
IMAGE_TAG  ?= localhost/ocp-bastion-bootc:1.0.0
OUTPUT_DIR ?= output
# pytest on PATH, else "python3 -m pytest". Override with: make test PYTEST=/path/to/pytest
PYTEST     ?= $(shell if command -v pytest >/dev/null 2>&1; then echo pytest; else echo python3 -m pytest; fi)

help:
	@echo "ocp-bastion-bootc targets:"
	@echo "  make lint            Run shellcheck, bash -n, and gitleaks (if installed)"
	@echo "  make test            Run full pytest validation suite"
	@echo "  make build-image     Build bootc OCI image (override BASE_IMAGE for RHEL 9)"
	@echo "  make build-iso       Build installer ISO via bootc-image-builder"
	@echo "  make build-qcow2     Build QCOW2 VM disk image via bootc-image-builder"
	@echo "  make build-raw       Build raw USB/bare-metal disk image via bootc-image-builder"
	@echo "  make bundle-offline  Create air-gapped offline OCI transfer bundle"
	@echo "  make clean           Remove local build outputs (./output only)"

lint:
	@for s in scripts/*.sh rootfs/usr/local/share/ocp-bastion/scripts/*.sh; do \
		bash -n "$$s"; \
		shellcheck "$$s"; \
	done
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks detect --no-git --redact --source .; \
	fi

test:
	$(PYTEST) -v tests/

build-image:
	./scripts/build-image.sh --base-image "$(BASE_IMAGE)" --tag "$(IMAGE_TAG)"

build-iso:
	./scripts/build-disk.sh --type iso --image "$(IMAGE_TAG)" --config bib/config.toml --output-dir "$(OUTPUT_DIR)"

build-qcow2:
	./scripts/build-disk.sh --type qcow2 --image "$(IMAGE_TAG)" --config bib/config.toml --output-dir "$(OUTPUT_DIR)"

build-raw:
	./scripts/build-disk.sh --type raw --image "$(IMAGE_TAG)" --config bib/config-usb.toml --output-dir "$(OUTPUT_DIR)"

bundle-offline:
	./scripts/bundle-offline.sh --bastion-image "$(IMAGE_TAG)" --output-dir "$(OUTPUT_DIR)/offline-bundle"

# Only ever removes the default ./output directory, never an overridden OUTPUT_DIR.
clean:
	rm -rf output .pytest_cache tests/__pycache__
