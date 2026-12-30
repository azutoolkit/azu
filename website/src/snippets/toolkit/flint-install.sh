curl -fsSL "https://github.com/azutoolkit/flint/releases/latest/download/flint-$(uname -s | tr A-Z a-z)-$(uname -m | sed s/aarch64/arm64/).tar.gz" | tar -xz flint
sudo mkdir -p /usr/local/bin && sudo install flint /usr/local/bin/
flint version
