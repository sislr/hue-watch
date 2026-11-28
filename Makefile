SDK_CFG := $(HOME)/Library/Application Support/Garmin/ConnectIQ/current-sdk.cfg
SDK_DIR := $(shell cat "$(SDK_CFG)" 2>/dev/null)
SDK_VERSION ?= 9.3.0
MONKEYC := $(SDK_DIR)/bin/monkeyc
DEVICE ?= fenix7pro
KEY ?= developer_key.der
VERSION := $(shell sed -n 's/.*<iq:application .*version="\([^"]*\)".*/\1/p' manifest.xml)
OUT := bin/HueLights-$(VERSION).prg

.PHONY: build sim setup check-sdk clean

build: check-sdk source/Secrets.mc $(KEY)
	@test -n "$(VERSION)" || { echo "No version=\"...\" on <iq:application> in manifest.xml"; exit 1; }
	"$(MONKEYC)" -d $(DEVICE) -f monkey.jungle -o $(OUT) -y $(KEY) -w
	@echo "Built $(OUT)"

sim: build
	"$(SDK_DIR)/bin/connectiq" &
	sleep 4
	"$(SDK_DIR)/bin/monkeydo" $(OUT) $(DEVICE)

setup:
	python3 setup/hue_setup.py

check-sdk:
	@test -x "$(MONKEYC)" || { echo "Connect IQ SDK not found. Install it with the SDK Manager (see README)."; exit 1; }
	@case "$(SDK_DIR)" in *-sdk-*-$(SDK_VERSION)-*) ;; *) echo "Connect IQ SDK $(SDK_VERSION) expected, but the SDK Manager has $(notdir $(patsubst %/,%,$(SDK_DIR))) selected. Select $(SDK_VERSION) there, or pass SDK_VERSION=..."; exit 1;; esac

source/Secrets.mc:
	@echo "source/Secrets.mc is missing. Run: make setup"; exit 1

$(KEY):
	openssl genrsa -out developer_key.pem 4096
	openssl pkcs8 -topk8 -inform PEM -outform DER -in developer_key.pem -out $(KEY) -nocrypt

clean:
	rm -rf bin/*.prg bin/*.prg.debug.xml
