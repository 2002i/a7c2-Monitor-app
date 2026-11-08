#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export GOPATH=/tmp/a7c2-go
export GOCACHE=/tmp/a7c2-go-cache
export GOBIN=/tmp/a7c2-tools
export PATH="$GOBIN:$PATH"
cd "$ROOT/ProtocolBridge"
go get -tool golang.org/x/mobile/cmd/gobind@v0.0.0-20261011034528-197770444867
go mod tidy
go install golang.org/x/mobile/cmd/gomobile@v0.0.0-20261011034528-197770444867
go install golang.org/x/mobile/cmd/gobind@v0.0.0-20261011034528-197770444867
gomobile bind -target=ios/arm64,iossimulator/amd64,iossimulator/arm64 -iosversion=15.0 -o "$ROOT/Vendor/SonyCameraBridge.xcframework" ./mobile
python3 - "$ROOT/Vendor/SonyCameraBridge.xcframework" <<'PY'
import pathlib,sys
for header in pathlib.Path(sys.argv[1]).rglob('Mobile.objc.h'):
    source=header.read_text()
    header.write_text(source.replace('- (nullable instancetype)init;', '- (nonnull instancetype)init;'))
PY
