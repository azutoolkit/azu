#!/usr/bin/env bash
# Builds bin/gin from the versions pinned in go.mod/go.sum (downloaded to the Go module cache, not the system).
set -euo pipefail
cd "$(dirname "$0")"
# GOTOOLCHAIN=local: build with the installed Go, never a downloaded toolchain. go-sqlite3 needs cgo (a C compiler).
export GOFLAGS=-mod=readonly CGO_ENABLED=1 GOTOOLCHAIN=local
go mod download
go build -o bin/gin .
